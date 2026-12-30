#include "assembly_render_activity.hpp"

#import <Foundation/Foundation.h>

AssemblyRenderActivity::AssemblyRenderActivity(bool requested) {
    if (!requested) {
        return;
    }
    @autoreleasepool {
        const NSActivityOptions options =
            NSActivityUserInitiatedAllowingIdleSystemSleep & ~NSActivitySuddenTerminationDisabled;
        id activity =
            [NSProcessInfo.processInfo beginActivityWithOptions:options
                                                         reason:@"Wave offline mix rendering"];
        token_ = (__bridge_retained void*)activity;
    }
}

AssemblyRenderActivity::~AssemblyRenderActivity() {
    if (token_ == nullptr) {
        return;
    }
    @autoreleasepool {
        id activity = (__bridge_transfer id)token_;
        [NSProcessInfo.processInfo endActivity:activity];
    }
}
