import Darwin
import Foundation

package struct LabFailure: LocalizedError {
    package let message: String
    package let status: Int32

    package init(_ message: String, status: Int32 = 4) {
        self.message = message
        self.status = status
    }

    package var errorDescription: String? { message }
}

package func labError(_ message: String) {
    // Refusals and errors are reported on one line, including OS-provided details.
    let line = message.split(whereSeparator: \.isNewline).joined(separator: " ")
    fputs(line + "\n", stderr)
}
