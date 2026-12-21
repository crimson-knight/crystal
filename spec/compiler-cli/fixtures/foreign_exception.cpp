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

// Give both searches a native root above the Crystal rescue. On Linux
// AArch64, mark the link register undefined here as at process entry,
// so unwinding stops before the startup frames of the test runner.
extern "C" void search_from_host(void (*callback)(uint64_t)) {
#if defined(__linux__) && defined(__aarch64__)
  __asm__ volatile(".cfi_undefined 30");
#endif
  callback(1);
  callback(UINT64_MAX);
}

// With no host handler, the search must return to this call.
extern "C" bool search_without_handler(uint64_t exception_class) {
  _Unwind_Exception exception = {};
  exception.exception_class = exception_class;
  return _Unwind_RaiseException(&exception) == _URC_END_OF_STACK;
}
