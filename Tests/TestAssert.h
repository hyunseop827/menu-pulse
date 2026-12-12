#import <Foundation/Foundation.h>

// Each test executable is one source file that includes this header once. The
// counter is static, so a second file would count its failures separately and
// main() would not see them.
static NSUInteger MPFailureCount = 0;

static void MPAssert(BOOL condition, NSString *message) {
    if (condition) {
        return;
    }

    MPFailureCount += 1;
    fprintf(stderr, "FAIL: %s\n", message.UTF8String);
}
