//
//  GeneratedIntents.swift
//  Replaces the classes intentbuilderc generates from Intents.intentdefinition and ViewApp.intentdefinition.
//

#if !os(tvOS)
import Intents

@objc(RefreshAllIntent)
public class RefreshAllIntent: INIntent, @unchecked Sendable {}

@objc public enum RefreshAllIntentResponseCode: Int {
    case unspecified = 0
    case ready
    case continueInApp
    case inProgress
    case success
    case failure
    case failureRequiringAppLaunch
}

@objc(RefreshAllIntentResponse)
public class RefreshAllIntentResponse: INIntentResponse, @unchecked Sendable {
    @objc public dynamic var localizedDescription: String?
    @objc public fileprivate(set) dynamic var code: RefreshAllIntentResponseCode = .unspecified

    @objc public convenience init(code: RefreshAllIntentResponseCode, userActivity: NSUserActivity?) {
        self.init()
        self.code = code
        self.userActivity = userActivity
    }

    @objc public static func failure(localizedDescription: String) -> RefreshAllIntentResponse {
        let response = RefreshAllIntentResponse(code: .failure, userActivity: nil)
        response.localizedDescription = localizedDescription
        return response
    }
}

@objc(RefreshAllIntentHandling)
public protocol RefreshAllIntentHandling: NSObjectProtocol {
    @objc(handleRefreshAll:completion:)
    func handle(intent: RefreshAllIntent, completion: @escaping (RefreshAllIntentResponse) -> Void)
    @objc(confirmRefreshAll:completion:)
    optional func confirm(intent: RefreshAllIntent, completion: @escaping (RefreshAllIntentResponse) -> Void)
}

@objc(App)
public class App: INObject, @unchecked Sendable {}

@objc(ViewAppIntent)
public class ViewAppIntent: INIntent, @unchecked Sendable {
    @objc public dynamic var app: App?
}

@objc(ViewAppIntentHandling)
public protocol ViewAppIntentHandling: NSObjectProtocol {
    @objc(provideAppOptionsCollectionForViewApp:withCompletion:)
    func provideAppOptionsCollection(for intent: ViewAppIntent, with completion: @escaping (INObjectCollection<App>?, Error?) -> Void)
}
#endif
