import CoreVideo
import Foundation

/// 从 CarPlay 画面里估出主页图标网格的形状（几列、几行）。
///
/// 只用「边缘能量 + 连通块」这一套，不依赖配色，所以深色/浅色主题都能用：
/// 图标是一块接近正方形的致密纹理，文字行的纹理是又宽又扁的一条，空白区几乎没有纹理。
/// 判断出列数之后，`上/下` 就能折算成「整行步数」，在只认一维滚轮的 CarPlay 上做出二维手感。
enum DucatiGridMapper {
    struct Layout: Equatable {
        var columns: Int
        var rows: Int
        var detected: Bool
        static let unknown = Layout(columns: 0, rows: 0, detected: false)
    }

    /// 采样步长：848×304 的画面按 4 像素采样，再按 4×4 采样点一格算能量。
    private static let sampleStep = 4
    private static let cellSamples = 4

    static func analyze(_ buffer: CVPixelBuffer) -> Layout {
        guard let luma = luminanceGrid(buffer) else { return .unknown }

        let cellW = luma.width / cellSamples
        let cellH = luma.height / cellSamples
        guard cellW >= 8, cellH >= 4 else { return .unknown }

        // 1. 每格的边缘能量
        var energy = [Float](repeating: 0, count: cellW * cellH)
        for cy in 0..<cellH {
            for cx in 0..<cellW {
                var sum: Float = 0
                let y0 = cy * cellSamples
                let x0 = cx * cellSamples
                for y in y0..<(y0 + cellSamples) {
                    for x in x0..<(x0 + cellSamples) {
                        let v = luma.pixels[y * luma.width + x]
                        if x + 1 < luma.width {
                            sum += abs(v - luma.pixels[y * luma.width + x + 1])
                        }
                        if y + 1 < luma.height {
                            sum += abs(v - luma.pixels[(y + 1) * luma.width + x])
                        }
                    }
                }
                energy[cy * cellW + cx] = sum
            }
        }

        // 2. 自适应阈值：取 85 分位，纹理明显的格子才算「有内容」
        let sorted = energy.sorted()
        let pivot = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.85))]
        guard pivot > 0.02 else { return .unknown }
        let threshold = max(pivot * 0.55, 0.02)
        var active = [Bool](repeating: false, count: energy.count)
        for i in energy.indices { active[i] = energy[i] >= threshold }

        // 3. 连通块
        var visited = [Bool](repeating: false, count: active.count)
        var boxes: [(x0: Int, y0: Int, x1: Int, y1: Int, cells: Int)] = []
        var stack: [Int] = []
        for start in active.indices where active[start] && !visited[start] {
            visited[start] = true
            stack.removeAll(keepingCapacity: true)
            stack.append(start)
            var x0 = start % cellW, x1 = x0, y0 = start / cellW, y1 = y0, cells = 0
            while let idx = stack.popLast() {
                let x = idx % cellW, y = idx / cellW
                cells += 1
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
                for dy in -1...1 {
                    for dx in -1...1 where dx != 0 || dy != 0 {
                        let nx = x + dx, ny = y + dy
                        guard nx >= 0, nx < cellW, ny >= 0, ny < cellH else { continue }
                        let n = ny * cellW + nx
                        if active[n] && !visited[n] { visited[n] = true; stack.append(n) }
                    }
                }
            }
            boxes.append((x0, y0, x1, y1, cells))
        }

        // 4. 只留接近正方形的块（图标），滤掉文字行、进度条、整片地图
        let icons = boxes.compactMap { box -> (cx: Double, cy: Double, w: Double, h: Double)? in
            let w = Double(box.x1 - box.x0 + 1)
            let h = Double(box.y1 - box.y0 + 1)
            guard w >= 2, h >= 2 else { return nil }
            let aspect = w / h
            guard aspect > 0.55, aspect < 1.9 else { return nil }
            let fill = Double(box.cells) / (w * h)
            guard fill > 0.45 else { return nil }
            return (Double(box.x0) + w / 2, Double(box.y0) + h / 2, w, h)
        }
        guard icons.count >= 3 else { return .unknown }

        let medianW = median(icons.map { $0.w })
        let medianH = median(icons.map { $0.h })

        // 5. 按 x 聚类成列；中间空隙远大于常规间距的地方切开（用来甩掉左侧常用 App 栏）
        let xs = icons.map { $0.cx }.sorted()
        var columnGroups: [[Double]] = []
        for x in xs {
            if var last = columnGroups.last, let ref = last.last, x - ref <= medianW * 0.9 {
                last.append(x); columnGroups[columnGroups.count - 1] = last
            } else {
                columnGroups.append([x])
            }
        }
        guard columnGroups.count >= 2 else { return .unknown }

        let gaps: [Double] = zip(columnGroups.dropFirst(), columnGroups).map { pair in
            (pair.0.first ?? 0) - (pair.1.last ?? 0)
        }
        let medianGap = median(gaps)
        var blocks: [[[Double]]] = [[columnGroups[0]]]
        for (i, group) in columnGroups.enumerated() where i > 0 {
            _ = group
            let gap = (group.first ?? 0) - (columnGroups[i - 1].last ?? 0)
            if medianGap > 0, gap > medianGap * 2.2 {
                blocks.append([group])
            } else {
                blocks[blocks.count - 1].append(group)
            }
        }
        // 主网格 = 列数最多的那一块
        guard let main = blocks.max(by: { $0.count < $1.count }), main.count >= 2 else { return .unknown }

        // 6. 同一块内按 y 聚行
        let minX = (main.first?.first ?? 0) - medianW
        let maxX = (main.last?.first ?? 0) + medianW
        let ys = icons.filter { $0.cx >= minX && $0.cx <= maxX }.map { $0.cy }.sorted()
        var rows = 0
        var lastY = -Double.infinity
        for y in ys where y - lastY > medianH * 0.75 {
            rows += 1
            lastY = y
        }

        let columns = main.count
        guard columns >= 2, columns <= 8 else { return .unknown }
        return Layout(columns: columns, rows: max(1, rows), detected: true)
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    private struct LumaGrid { var width: Int; var height: Int; var pixels: [Float] }

    private static func luminanceGrid(_ buffer: CVPixelBuffer) -> LumaGrid? {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }

        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard width > 32, height > 16 else { return nil }

        let outW = max(1, width / sampleStep)
        let outH = max(1, height / sampleStep)
        var pixels = [Float](repeating: 0, count: outW * outH)

        if format == kCVPixelFormatType_32BGRA, let base = CVPixelBufferGetBaseAddress(buffer) {
            let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            for oy in 0..<outH {
                let sy = min(height - 1, oy * sampleStep)
                let row = ptr + sy * rowBytes
                for ox in 0..<outW {
                    let sx = min(width - 1, ox * sampleStep)
                    let p = row + sx * 4
                    let b = Float(p[0]), g = Float(p[1]), r = Float(p[2])
                    pixels[oy * outW + ox] = (0.0722 * b + 0.7152 * g + 0.2126 * r) / 255
                }
            }
            return LumaGrid(width: outW, height: outH, pixels: pixels)
        }

        // 420 的 Y 平面直接当亮度用
        if format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            || format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
           let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) {
            let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            for oy in 0..<outH {
                let sy = min(height - 1, oy * sampleStep)
                let row = ptr + sy * rowBytes
                for ox in 0..<outW {
                    let sx = min(width - 1, ox * sampleStep)
                    pixels[oy * outW + ox] = Float(row[sx]) / 255
                }
            }
            return LumaGrid(width: outW, height: outH, pixels: pixels)
        }
        return nil
    }
}