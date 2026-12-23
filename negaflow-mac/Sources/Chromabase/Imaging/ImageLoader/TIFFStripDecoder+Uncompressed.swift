import Foundation

extension TIFFStripDecoder {
    /// 무압축 스트립을 메모리로 그대로 옮긴다.
    ///
    /// 스캐너 프로그램은 화상 전체를 스트립 하나로 저장한다. Image I/O 는 화상 조각을 하나 읽을 때마다
    /// 그 스트립을 처음부터 끝까지 다시 읽어서, 큰 스캔일수록 같은 파일을 여러 번 읽었다
    /// (2304×21180 16bit 292MB 에서 3.7초, 한 번에 옮기면 0.2초).
    ///
    /// 파일을 메모리에 붙이지 않고 `pread` 로 읽는다. 읽는 동안 파일이 짧아져도 실패로 끝난다.
    static func readUncompressed(
        _ url: URL, header: Header, rowBytes: Int, into output: UnsafeMutablePointer<UInt8>
    ) -> Bool {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        let rowsPerPiece = max(1, uncompressedPieceBytes / rowBytes)
        var pieces: [(offset: Int, firstRow: Int, rows: Int)] = []
        for strip in header.stripOffsets.indices {
            let firstRow = strip * header.rowsPerStrip
            let rows = min(header.rowsPerStrip, header.height - firstRow)
            guard header.stripByteCounts[strip] >= rows * rowBytes else { return false }
            for start in stride(from: 0, to: rows, by: rowsPerPiece) {
                pieces.append((header.stripOffsets[strip] + start * rowBytes, firstRow + start,
                               min(rowsPerPiece, rows - start)))
            }
        }
        let failed = Failure()
        let destination = Output(base: output)
        let work = pieces
        performOnWorkers(work.count) { index in
            if failed.isSet { return }
            let piece = work[index]
            let rows = destination.base + piece.firstRow * rowBytes
            guard readFully(descriptor, into: rows, count: piece.rows * rowBytes, offset: piece.offset) else {
                failed.set(); return
            }
            finish(rows, rows: piece.rows, header: header, rowBytes: rowBytes)
        }
        return !failed.isSet
    }

    /// 한 번에 읽는 크기. 스트립 하나가 화상 전체여도 코어마다 나눠 읽는다.
    private static let uncompressedPieceBytes = 4 << 20

    private static func readFully(
        _ descriptor: Int32, into output: UnsafeMutablePointer<UInt8>, count: Int, offset: Int
    ) -> Bool {
        var done = 0
        while done < count {
            let got = pread(descriptor, output + done, count - done, off_t(offset + done))
            if got > 0 { done += got } else if got == 0 || errno != EINTR { return false }
        }
        return true
    }

    /// 조각마다 출력 행이 겹치지 않는다.
    private struct Output: @unchecked Sendable {
        let base: UnsafeMutablePointer<UInt8>
    }
}
