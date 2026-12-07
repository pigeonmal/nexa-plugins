import Foundation

public struct YouTubeClient: Sendable {
    public let clientName: String
    public let clientVersion: String
    public let clientId: String
    public let userAgent: String
    public let osName: String?
    public let osVersion: String?
    public let deviceMake: String?
    public let deviceModel: String?
    public let androidSdkVersion: String?
    public let platform: String?
    public let friendlyName: String?
    public let loginSupported: Bool
    public let loginRequired: Bool
    public let useSignatureTimestamp: Bool
    public let isEmbedded: Bool
    public let useWebPoTokens: Bool
    public let requirePoToken: Bool
    public let recommendPoToken: Bool
    public let poTokenBinding: PoTokenBindingKind
    public let includeUserAgentInContext: Bool
    public let useMusicPlayerEndpoint: Bool
    public let skipPlayerResponseValidation: Bool

    public init(
        clientName: String,
        clientVersion: String,
        clientId: String,
        userAgent: String,
        osName: String? = nil,
        osVersion: String? = nil,
        deviceMake: String? = nil,
        deviceModel: String? = nil,
        androidSdkVersion: String? = nil,
        platform: String? = nil,
        friendlyName: String? = nil,
        loginSupported: Bool = false,
        loginRequired: Bool = false,
        useSignatureTimestamp: Bool = false,
        isEmbedded: Bool = false,
        useWebPoTokens: Bool = false,
        requirePoToken: Bool = false,
        recommendPoToken: Bool = false,
        poTokenBinding: PoTokenBindingKind = .videoID,
        includeUserAgentInContext: Bool = false,
        useMusicPlayerEndpoint: Bool = false,
        skipPlayerResponseValidation: Bool = false
    ) {
        self.clientName = clientName
        self.clientVersion = clientVersion
        self.clientId = clientId
        self.userAgent = userAgent
        self.osName = osName
        self.osVersion = osVersion
        self.deviceMake = deviceMake
        self.deviceModel = deviceModel
        self.androidSdkVersion = androidSdkVersion
        self.platform = platform
        self.friendlyName = friendlyName
        self.loginSupported = loginSupported
        self.loginRequired = loginRequired
        self.useSignatureTimestamp = useSignatureTimestamp
        self.isEmbedded = isEmbedded
        self.useWebPoTokens = useWebPoTokens
        self.requirePoToken = requirePoToken
        self.recommendPoToken = recommendPoToken
        self.poTokenBinding = poTokenBinding
        self.includeUserAgentInContext = includeUserAgentInContext
        self.useMusicPlayerEndpoint = useMusicPlayerEndpoint
        self.skipPlayerResponseValidation = skipPlayerResponseValidation
    }

    public func playerEndpoint() -> String {
        if useMusicPlayerEndpoint || clientName == "WEB_REMIX" {
            return "https://music.youtube.com/youtubei/v1/player?prettyPrint=false"
        } else if clientName == "MWEB" {
            return "https://m.youtube.com/youtubei/v1/player?prettyPrint=false"
        } else {
            return "https://www.youtube.com/youtubei/v1/player?prettyPrint=false"
        }
    }

    public func buildContext(visitorData: String?) -> [String: Any] {
        var clientJson: [String: Any] = [
            "clientName": clientName,
            "clientVersion": clientVersion,
            "hl": "en",
            "gl": "US"
        ]

        if let vd = visitorData, !vd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            clientJson["visitorData"] = vd
        }
        if includeUserAgentInContext {
            clientJson["userAgent"] = userAgent
        }
        if let osName = osName { clientJson["osName"] = osName }
        if let osVersion = osVersion { clientJson["osVersion"] = osVersion }
        if let deviceMake = deviceMake { clientJson["deviceMake"] = deviceMake }
        if let deviceModel = deviceModel { clientJson["deviceModel"] = deviceModel }
        if let androidSdkVersion = androidSdkVersion { clientJson["androidSdkVersion"] = androidSdkVersion }
        if let platform = platform { clientJson["platform"] = platform }

        var context: [String: Any] = ["client": clientJson]
        if isEmbedded {
            context["thirdParty"] = ["embedUrl": "https://www.google.com"]
        }
        return context
    }
}
