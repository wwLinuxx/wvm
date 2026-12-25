import SwiftUI
import WVMKit

/// The cores of this Mac: large ones are fast, small ones save power. The bright ones belong to the VM. Changes are made in the settings only.
struct CoreMap: View {
    let cores: Int, busy: Double, system: String
    private let chip = MacChip.this

    private func core(_ number: Int, side: CGFloat) -> some View {
        let given = number <= cores, shape = RoundedRectangle(cornerRadius: side * 0.2, style: .continuous)
        // The busy cores are drawn from the first one on; macOS decides where the work really runs.
        let load = given ? min(1, max(0, busy - Double(number - 1))) : 0
        return shape.fill(given ? Color.white.opacity(0.62 + 0.38 * load) : .white.opacity(0.10))
            .overlay(shape.strokeBorder(.white.opacity(given ? 0 : 0.35), lineWidth: 1))
            .shadow(color: .white.opacity(0.75 * load), radius: 6 * load)
            .frame(width: side, height: side).padding(3)
    }

    private func block(_ range: ClosedRange<Int>, side: CGFloat, rows: Int) -> some View {
        let columns = Int((Double(range.count) / Double(rows)).rounded(.up))
        return Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            ForEach(0..<rows, id: \.self) { row in
                GridRow {
                    ForEach(0..<columns, id: \.self) { column in
                        let number = range.lowerBound + row * columns + column
                        if number <= range.upperBound { core(number, side: side) }
                    }
                }
            }
        }
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            block(1...chip.fast, side: 28, rows: 2)
            if chip.efficient > 0 { block(chip.fast + 1...chip.cores, side: 18, rows: 2) }
        }
        .animation(.easeOut(duration: 0.25), value: busy)
        .accessibilityElement(children: .ignore).accessibilityLabel("Cores for \(system)").accessibilityValue("\(cores) of \(chip.cores)")
    }
}

/// The memory of this Mac as one bar: what the VM gets, what WVM adds, what is left.
struct MemoryBar: View {
    let megabytes: Int, system: String
    private var total: Double { Double(ProcessInfo.processInfo.physicalMemory >> 20) }
    /// What the translator and QEMU use on top of the memory of the VM.
    static let own = 2560

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            GeometryReader { space in
                let width = space.size.width, guest = min(width, width * Double(megabytes) / total), wvm = min(width - guest, width * Double(Self.own) / total)
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.white.opacity(0.10))
                    Rectangle().fill(.white.opacity(0.34)).frame(width: guest + wvm)
                    Rectangle().fill(.white).frame(width: guest)
                    ForEach(1..<max(2, Int(total / 4096)), id: \.self) { step in
                        let at = width * Double(step) * 4096 / total
                        Rectangle().fill(at < guest ? Plate.blue.opacity(0.22) : .white.opacity(0.22)).frame(width: 1, height: 10).offset(x: at)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.white.opacity(0.35), lineWidth: 1))
            }
            .frame(height: 34)
            HStack(spacing: 14) {
                key(.white, "\(system) \(Say.gigabytes(megabytes))")
                key(.white.opacity(0.42), "WVM about \(Say.gigabytes(Self.own))")
                key(.white.opacity(0.14), "Mac \(max(0, Int((total - Double(megabytes + Self.own)) / 1024))) GB")
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("Memory for \(system)").accessibilityValue(Say.gigabytes(megabytes))
    }

    private func key(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2.5).fill(color).overlay(RoundedRectangle(cornerRadius: 2.5).strokeBorder(.white.opacity(0.45), lineWidth: 1)).frame(width: 10, height: 10)
            Text(text).font(.system(size: 12)).monospacedDigit().foregroundStyle(.white.opacity(0.85))
        }
    }
}

/// The disk of the VM as sheets: the image that is only read, and the changes on it.
struct DiskSheets: View {
    let hasImage: Bool
    private func sheet(_ fill: Color, line: Color, dash: [CGFloat] = []) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return shape.fill(fill).overlay(shape.strokeBorder(line, style: StrokeStyle(lineWidth: 1.2, dash: dash)))
            .frame(width: 44, height: 44).rotationEffect(.degrees(45)).scaleEffect(x: 1, y: 0.52)
    }
    var body: some View {
        ZStack {
            if hasImage { sheet(Plate.blue, line: .white.opacity(0.7), dash: [4, 3]).offset(y: 14) }
            sheet(.white, line: .white).offset(y: hasImage ? -14 : 0)
        }
        .frame(width: 66, height: hasImage ? 66 : 40).accessibilityHidden(true)
    }
}

/// One setting on the lower plate, to read only: "Network, NAT, Internet through the Mac".
struct Connection: View {
    let title: String, value: String, about: String
    init(_ title: String, _ value: String, _ about: String) { self.title = title; self.value = value; self.about = about }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).foregroundStyle(.secondary)
                Text(value).fontWeight(.medium).monospacedDigit()
            }
            .font(.system(size: 13))
            Text(about).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
