import IOSurface

/// Reduces a captured frame to "one flat colour, nothing at all, or something drawn?".
///
/// A window capture that stops carrying the window does not have to look wrong: the frame can be one unbroken fill (a
/// window whose surface went away, a stream that keeps sending its first frame), which the overlay then draws as a
/// blank or white window for as long as nobody rebuilds the capture. Reading a frame this way is what lets
/// `InPlaceSession` notice, and it is also how a fully transparent frame — no window content at all — is kept off the
/// screen instead of being drawn as a hole through to the backdrop.
enum FrameSampler {
    struct Sample: Equatable {
        var r: UInt8
        var g: UInt8
        var b: UInt8
        var a: UInt8
    }

    enum Verdict: Equatable {
        /// Every sample is the same colour (within tolerance): nothing is drawn.
        case flat
        /// Every sample is fully transparent: the frame has no window content at all, which no window can look like.
        case empty
        /// At least two samples differ: the frame contains something.
        case content
        /// The frame could not be read. Callers must not act on this.
        case unknown
    }

    static func verdict(_ samples: [Sample], tolerance: Int = 4) -> Verdict {
        guard let first = samples.first else { return .unknown }
        for s in samples {
            if abs(Int(s.r) - Int(first.r)) > tolerance || abs(Int(s.g) - Int(first.g)) > tolerance
                || abs(Int(s.b) - Int(first.b)) > tolerance || abs(Int(s.a) - Int(first.a)) > tolerance {
                return .content
            }
        }
        return first.a <= 2 ? .empty : .flat
    }

    /// Whether the two frames differ in more than a couple of samples.
    ///
    /// Almost every window has something that changes on its own — a blinking caret, a clock, a spinner — and treating
    /// that as "the window is drawing" would keep the capture at 60 frames a second for a window nobody is touching. A
    /// handful of changed samples out of `grid * grid` is that kind of noise; anything more is real motion.
    static func isSignificantChange(from old: [Sample], to new: [Sample], tolerance: Int = 4) -> Bool {
        guard old.count == new.count, !old.isEmpty else { return true }
        var changed = 0
        for i in old.indices {
            let a = old[i], b = new[i]
            if abs(Int(a.r) - Int(b.r)) > tolerance || abs(Int(a.g) - Int(b.g)) > tolerance
                || abs(Int(a.b) - Int(b.b)) > tolerance || abs(Int(a.a) - Int(b.a)) > tolerance {
                changed += 1
            }
        }
        return changed > max(1, old.count / 50) // more than 2% of the samples
    }

    struct Reading: Equatable {
        var verdict: Verdict
        var samples: [Sample]
    }

    static func read(of surface: IOSurface, grid: Int = 16) -> Reading? {
        let s = samples(of: surface, grid: grid)
        guard !s.isEmpty else { return nil }
        return Reading(verdict: verdict(s), samples: s)
    }

    /// `grid` x `grid` samples of the surface, in BGRA order as ScreenCaptureKit writes it.
    static func samples(of surface: IOSurface, grid: Int = 16) -> [Sample] {
        let side = max(1, grid)
        let width = surface.width
        let height = surface.height
        guard width > 0, height > 0, surface.bytesPerElement == 4, surface.bytesPerRow >= width * 4 else { return [] }
        guard IOSurfaceLock(surface, .readOnly, nil) == kIOReturnSuccess else { return [] }
        defer { IOSurfaceUnlock(surface, .readOnly, nil) }

        let rowBytes = surface.bytesPerRow
        let bytes = surface.baseAddress.assumingMemoryBound(to: UInt8.self)
        var out: [Sample] = []
        out.reserveCapacity(side * side)
        for row in 0..<side {
            let y = min(height - 1, (height * (2 * row + 1)) / (2 * side))
            let line = y * rowBytes
            for column in 0..<side {
                let x = min(width - 1, (width * (2 * column + 1)) / (2 * side))
                let offset = line + x * 4
                out.append(Sample(r: bytes[offset + 2], g: bytes[offset + 1], b: bytes[offset], a: bytes[offset + 3]))
            }
        }
        return out
    }
}
