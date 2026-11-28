load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")

swift_library(
    name = "RGCinemaUI",
    module_name = "RGCinemaUI",
    srcs = glob([
        "Sources/**/*.swift",
    ]),
    copts = [],
    deps = [
        "//Reza/RGCinemaCore:RGCinemaCore",
        "//submodules/Display:Display",
        "//submodules/TelegramCore:TelegramCore",
        "//submodules/Postbox:Postbox",
        "//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit",
        "//submodules/AccountContext:AccountContext",
        "//submodules/TelegramPresentationData:TelegramPresentationData",
        "//submodules/TinyThumbnail:TinyThumbnail",
        "//submodules/MediaResources:MediaResources",
    ],
    visibility = [
        "//visibility:public",
    ],
)
