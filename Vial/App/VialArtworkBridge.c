#include "VialArtworkBridge.h"

#if DEBUG && defined(__arm64__) && !__is_target_environment(simulator)
// URL? is passed indirectly from Swift. CGSize is two floating-point
// arguments on arm64, and the Swift instance goes in the swiftself register.
typedef void __attribute__((swiftcall)) (*SetArtwork)(
    const void *image, const void *videoURL, double width, double height,
    const void *view __attribute__((swift_context))
);
#endif

bool VialSetStaticArtwork(const void *symbol, const void *view, const void *image,
                          const void *videoURL, double width, double height) {
#if DEBUG && defined(__arm64__) && !__is_target_environment(simulator)
    ((SetArtwork)symbol)(image, videoURL, width, height, view);
    return true;
#else
    return false;
#endif
}
