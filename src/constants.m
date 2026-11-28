// Global constants that are new in iOS 16.x and imported by Spotify.
#import <Foundation/Foundation.h>

#define EXPORT __attribute__((visibility("default")))

// UIKit, iOS 16.0. iOS 15 has no non-interactive external display role, so the
// value never matches a real session role, which is the correct behaviour.
EXPORT NSString *const UIWindowSceneSessionRoleExternalDisplayNonInteractive =
    @"UIWindowSceneSessionRoleExternalDisplayNonInteractive";

// StoreKit, iOS 16.1. Only used as an SKStoreProductViewController parameter key
// for ad attribution; iOS 15 ignores unknown keys.
EXPORT NSString *const SKStoreProductParameterAdNetworkSourceIdentifier = @"adNetworkSourceIdentifier";
