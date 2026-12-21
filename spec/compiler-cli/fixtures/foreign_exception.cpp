// Compile as Objective-C++ on macOS and C++ on Linux.
#include <stdint.h>
#include <unwind.h>
#ifdef __OBJC__
#import <Foundation/Foundation.h>
#endif

extern "C" bool catch_in_host(void (*callback)(void *)) {
#ifdef __OBJC__
  @autoreleasepool {
    NSException *original = [NSException exceptionWithName:@"Fixture" reason:@"foreign" userInfo:nil];
    @try {
      callback(original);
    } @catch (NSException *caught) {
      return caught == original;
    }
  }
#else
  char marker;
  void *original = &marker;
  try {
    callback(original);
  } catch (void *caught) {
    return caught == original;
  }
#endif
  return false;
}

extern "C" void throw_in_host(void *original) {
#ifdef __OBJC__
  @throw (NSException *)original;
#else
  throw original;
#endif
}

// Return the native unwinder's reason to the caller with no host handler.
extern "C" _Unwind_Reason_Code search_without_handler(uint64_t exception_class) {
  _Unwind_Exception exception = {};
  exception.exception_class = exception_class;
  return _Unwind_RaiseException(&exception);
}
