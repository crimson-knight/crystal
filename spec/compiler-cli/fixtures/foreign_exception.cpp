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

extern "C" uint32_t search_without_handler(void *header) {
  return _Unwind_RaiseException(static_cast<_Unwind_Exception *>(header));
}

extern "C" bool matches_native_search(uint64_t exception_class, uint32_t (*callback)(void *)) {
  _Unwind_Exception exception = {};
  exception.exception_class = exception_class;
  const uint32_t result = callback(&exception);
#if defined(__linux__) && defined(__aarch64__)
  // The CI image's arm64 libgcc returns the low word of the header address
  // even in a pure C++ program. Compare at the same address with fresh state.
  exception = {};
  exception.exception_class = exception_class;
  const uint32_t native = search_without_handler(&exception);
  if (native != _URC_END_OF_STACK && native != static_cast<uint32_t>(reinterpret_cast<uintptr_t>(&exception)))
    return false;
  return result == native;
#else
  return result == _URC_END_OF_STACK;
#endif
}
