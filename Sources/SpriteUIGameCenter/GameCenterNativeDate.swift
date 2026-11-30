import Foundation

/// GameKit can return nil for date properties imported as nonoptional `Date`.
/// Read the public Objective-C property without forcing NSDate-to-Date bridging.
func gameCenterNativeDate(from object: NSObject, forKey key: String) -> Date? {
    object.value(forKey: key) as? Date
}
