import CAvppEngine
import Foundation
import Testing
@testable import AVeryPersonalPainterCore

@Suite("StrokeSampleRingBuffer")
struct StrokeSampleRingBufferTests {
    private func makeSample(index: Int) -> StrokeSampleC {
        StrokeSampleC(
            x: Float(index),
            y: Float(index) * 0.5,
            pressure: 0.5,
            altitude: Float.pi * 0.5,
            azimuth: 0.0,
            barrel_rotation: 0.0,
            time_sec: Double(index) * 0.004,
            phase: StrokePhaseChoice.move.ffiValue,
            pointer_kind: PointerKindChoice.pen.ffiValue,
            buttons_mask: 1,
            _reserved: 0
        )
    }

    @Test("Push and drain preserves exact FIFO ordering and zero-copy count")
    func pushAndDrainFIFO() {
        let ring = StrokeSampleRingBuffer()
        #expect(ring.isEmpty)
        #expect(!ring.isFull)
        #expect(ring.bufferedCount == 0)

        for i in 0..<64 {
            ring.append(makeSample(index: i))
        }
        #expect(!ring.isEmpty)
        #expect(!ring.isFull)
        #expect(ring.bufferedCount == 64)

        var sliceCount = 0
        var drainedX: [Float] = []
        ring.drain { ptr, count in
            sliceCount += 1
            for j in 0..<count {
                drainedX.append(ptr[j].x)
            }
        }

        #expect(sliceCount == 1)
        #expect(drainedX.count == 64)
        #expect(drainedX.first == 0.0)
        #expect(drainedX.last == 63.0)
        #expect(ring.isEmpty)
        #expect(ring.bufferedCount == 0)
    }

    @Test("Overflowing beyond 1024 retains latest 1024 samples in at most 2 contiguous slices")
    func overflowSafetyAndWrapAroundDrain() {
        let ring = StrokeSampleRingBuffer()
        let totalPushed = StrokeSampleRingBuffer.capacity + 476 // 1500 samples

        for i in 0..<totalPushed {
            ring.append(makeSample(index: i))
        }

        #expect(ring.isFull)
        #expect(ring.bufferedCount == StrokeSampleRingBuffer.capacity)

        var sliceCount = 0
        var totalDrained = 0
        var collectedIndices: [Int] = []
        collectedIndices.reserveCapacity(StrokeSampleRingBuffer.capacity)

        ring.drain { ptr, count in
            sliceCount += 1
            totalDrained += count
            for j in 0..<count {
                collectedIndices.append(Int(ptr[j].x))
            }
        }

        #expect(sliceCount == 2)
        #expect(totalDrained == StrokeSampleRingBuffer.capacity)
        #expect(collectedIndices.first == 476)
        #expect(collectedIndices.last == 1499)
        #expect(collectedIndices == Array(476..<1500))
        #expect(ring.isEmpty)
        #expect(ring.bufferedCount == 0)
    }

    @Test("Clear discards buffered samples and empty drain is a safe no-op")
    func clearAndEmptyDrain() {
        let ring = StrokeSampleRingBuffer()
        for i in 0..<12 {
            ring.append(makeSample(index: i))
        }
        ring.clear()
        #expect(ring.isEmpty)
        #expect(ring.bufferedCount == 0)

        var invoked = false
        ring.drain { _, _ in
            invoked = true
        }
        #expect(!invoked)
    }
}
