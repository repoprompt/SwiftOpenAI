#if os(Linux) || os(Windows)
    import Foundation
    #if canImport(FoundationNetworking)
        import FoundationNetworking
    #endif

    // `URLSession.bytes(for:delegate:)` (URLSession.AsyncBytes) is not
    // implemented by FoundationNetworking on Linux/Windows. This compatibility
    // sequence buffers the response body via `data(for:)` and then replays
    // it as an AsyncStream<UInt8>, preserving the `.lines` and `.reduce`
    // call-site semantics. Streaming latency is degraded there (events
    // arrive after the full response), but correctness is preserved.
    extension URLSession {
        func bytes(
            for request: URLRequest,
            delegate: URLSessionTaskDelegate?
        ) async throws -> (URLSessionBytesCompatSequence, URLResponse) {
            let (data, response) = try await data(for: request, delegate: delegate)
            let stream = AsyncStream<UInt8>(bufferingPolicy: .unbounded) { continuation in
                for byte in data {
                    continuation.yield(byte)
                }
                continuation.finish()
            }
            return (URLSessionBytesCompatSequence(stream: stream), response)
        }
    }

    struct URLSessionBytesCompatSequence: AsyncSequence {
        typealias Element = UInt8

        let stream: AsyncStream<UInt8>

        func makeAsyncIterator() -> AsyncStream<UInt8>.AsyncIterator {
            stream.makeAsyncIterator()
        }

        var lines: URLSessionBytesCompatLines {
            URLSessionBytesCompatLines(stream: stream)
        }
    }

    struct URLSessionBytesCompatLines: AsyncSequence {
        typealias Element = String

        let stream: AsyncStream<UInt8>

        func makeAsyncIterator() -> Iterator {
            Iterator(inner: stream.makeAsyncIterator())
        }

        struct Iterator: AsyncIteratorProtocol {
            var inner: AsyncStream<UInt8>.AsyncIterator
            var buffer: [UInt8] = []
            var finished = false

            mutating func next() async throws -> String? {
                while true {
                    if let newlineIndex = buffer.firstIndex(of: 10) {
                        var lineBytes = Array(buffer[..<newlineIndex])
                        buffer.removeFirst(newlineIndex + 1)
                        if lineBytes.last == 13 {
                            lineBytes.removeLast()
                        }
                        return String(decoding: lineBytes, as: UTF8.self)
                    }
                    if finished {
                        if buffer.isEmpty { return nil }
                        let line = String(decoding: buffer, as: UTF8.self)
                        buffer.removeAll()
                        return line
                    }
                    guard let byte = try await inner.next() else {
                        finished = true
                        continue
                    }
                    buffer.append(byte)
                }
            }
        }
    }
#endif
