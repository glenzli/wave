#include "assembly_impact_activity.hpp"

#import <Foundation/Foundation.h>

AssemblyImpactActivity::AssemblyImpactActivity(bool requested) {
    if (!requested) {
        return;
    }
    @autoreleasepool {
        // The scan is still user-requested after the audition reaches its end.
        const NSActivityOptions options =
            NSActivityUserInitiatedAllowingIdleSystemSleep & ~NSActivitySuddenTerminationDisabled;
        id activity =
            [NSProcessInfo.processInfo beginActivityWithOptions:options
                                                         reason:@"Wave mix impact measurement"];
        token_ = (__bridge_retained void*)activity;
    }
}

AssemblyImpactActivity::~AssemblyImpactActivity() {
    if (token_ == nullptr) {
        return;
    }
    @autoreleasepool {
        id activity = (__bridge_transfer id)token_;
        [NSProcessInfo.processInfo endActivity:activity];
    }
}
