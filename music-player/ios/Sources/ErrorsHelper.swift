import Foundation

enum ErrorsHelper {
    static func isNetworkRelated(_ error: Error) -> Bool {
        if let urlError = error as? URLError {
            return [
                .notConnectedToInternet, .networkConnectionLost, .timedOut,
                .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed
            ].contains(urlError.code)
        }
        let message = error.localizedDescription.lowercased()
        return message.contains("network") || message.contains("connection") || message.contains("timed out")
    }

    static func shouldInvalidateResolvedStream(_ error: Error) -> Bool {
        if let status = httpStatusCode(error), [403, 416].contains(status) { return true }
        let message = error.localizedDescription.lowercased()
        return message.contains("expired") || message.contains("range") || message.contains("content-range")
            || message.contains("truncated") || message.contains("unexpected end")
    }

    static func isRangeNotSatisfiable(_ error: Error) -> Bool {
        httpStatusCode(error) == 416
    }

    static func playbackErrorCode(_ error: Error) -> Double {
        if let urlError = error as? URLError { return Double(urlError.errorCode) }
        return Double((error as NSError).code)
    }

    private static func httpStatusCode(_ error: Error) -> Int? {
        var current: NSError? = error as NSError
        while let value = current {
            if value.domain == MusicHTTPStatusError.errorDomain {
                return value.code
            }
            if let response = value.userInfo["NSHTTPURLResponse"] as? HTTPURLResponse {
                return response.statusCode
            }
            current = value.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return nil
    }
}
