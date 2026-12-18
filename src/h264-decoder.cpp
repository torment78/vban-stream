// SPDX-License-Identifier: GPL-2.0-or-later
#include "h264-decoder.hpp"
#include <algorithm>
#include <cerrno>
#include <climits>
#include <cstring>
#ifdef _WIN32
#include <windows.h>
#else
#include <dlfcn.h>
#if defined(__APPLE__)
#include <mach-o/dyld.h>
#endif
#endif
namespace vban {
PictureKind picture_kind(const uint8_t *p, size_t n) {
    static const uint8_t png[8]{0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a};
    if (n >= 3 && p[0] == 0xff && p[1] == 0xd8 && p[2] == 0xff) return PictureKind::jpeg;
    if (n >= 8 && !std::memcmp(p, png, 8)) return PictureKind::png;
    // Annex B: an access unit starts with a 4- or 3-byte start code.
    if (n >= 5 && !p[0] && !p[1] && ((p[2] == 1) || (!p[2] && p[3] == 1))) return PictureKind::h264;
    return PictureKind::other;
}
H264Units scan_h264(const uint8_t *p, size_t n) {
    H264Units units;
    size_t i = 0;
    auto next_start = [&](size_t from) {
        for (size_t k = from; k + 2 < n; ++k)
            if (!p[k] && !p[k + 1] && p[k + 2] == 1) return k;
        return n;
    };
    i = next_start(0);
    while (i < n) {
        const size_t begin = i + 3, end_code = next_start(begin);
        size_t end = end_code;
        while (end > begin && !p[end - 1]) --end; // zeros belong to the next 4-byte start code
        if (begin < end) {
            switch (p[begin] & 0x1f) {
            case 5: units.idr = true; break;
            case 1: units.slice = true; break;
            case 7:
                if (!units.sps) units.sps_bytes.assign(p + begin, p + end);
                units.sps = true; break;
            case 8: units.pps = true; break;
            default: break;
            }
        }
        i = end_code;
    }
    return units;
}

namespace {
// Only these leading members are used; they have kept their places in FFmpeg 6, 7 and 8.
struct PacketHead { void *buf; int64_t pts, dts; uint8_t *data; int size; };
struct FrameHead { uint8_t *data[8]; int linesize[8]; uint8_t **extended_data; int width, height, nb_samples, format; };
constexpr int pix_fmt_yuv420p = 0, pix_fmt_yuvj420p = 12;
constexpr int averror_eagain = -EAGAIN;
constexpr int averror_eof = -int(uint32_t('E') | (uint32_t('O') << 8) | (uint32_t('F') << 16) | (uint32_t(' ') << 24));
constexpr int max_side = 4096;
constexpr int64_t max_pixels = 4096LL * 2160;

struct FFmpeg {
    const void *(*find_decoder_by_name)(const char *) = nullptr;
    void *(*alloc_context3)(const void *) = nullptr;
    int (*open2)(void *, const void *, void **) = nullptr;
    int (*send_packet)(void *, const void *) = nullptr;
    int (*receive_frame)(void *, void *) = nullptr;
    void (*flush_buffers)(void *) = nullptr;
    void (*free_context)(void **) = nullptr;
    void *(*packet_alloc)() = nullptr;
    void (*packet_free)(void **) = nullptr;
    int (*new_packet)(void *, int) = nullptr;
    void (*packet_unref)(void *) = nullptr;
    unsigned (*codec_version)() = nullptr;
    void *(*frame_alloc)() = nullptr;
    void (*frame_free)(void **) = nullptr;
    void (*frame_unref)(void *) = nullptr;
    int (*opt_set)(void *, const char *, const char *, int) = nullptr;
    int (*opt_get_int)(void *, const char *, int, int64_t *) = nullptr;
    int (*strerror)(int, char *, size_t) = nullptr;
    unsigned (*util_version)() = nullptr;
    bool ok = false;
    std::string description;
};
// avcodec major with its own avutil major: FFmpeg 8, 7 and 6.
constexpr int versions[][2]{{62, 60}, {61, 59}, {60, 58}};

#ifdef _WIN32
using Library = HMODULE;
void *find_symbol(Library library, const char *name) { return reinterpret_cast<void *>(GetProcAddress(library, name)); }
Library open_library(const std::string &name, bool loaded_only) {
    const std::wstring wide(name.begin(), name.end());
    HMODULE module = nullptr;
    if (loaded_only) return GetModuleHandleExW(0, wide.c_str(), &module) ? module : nullptr;
    // Only look beside OBS and in Windows' trusted DLL directories.
    return LoadLibraryExW(wide.c_str(), nullptr, LOAD_LIBRARY_SEARCH_DEFAULT_DIRS);
}
std::string library_name(const char *base, int major) { return std::string(base) + "-" + std::to_string(major) + ".dll"; }
#else
using Library = void *;
void *find_symbol(Library library, const char *name) { return dlsym(library, name); }
Library open_library(const std::string &name, bool loaded_only) {
#if defined(__APPLE__)
    if (loaded_only) {
        // OBS loads FFmpeg from its own bundle; use that exact file.
        for (uint32_t i = 0, count = _dyld_image_count(); i < count; ++i) {
            const char *path = _dyld_get_image_name(i);
            if (!path) continue;
            const char *slash = std::strrchr(path, '/');
            if (name == (slash ? slash + 1 : path)) return dlopen(path, RTLD_LAZY | RTLD_LOCAL);
        }
        return nullptr;
    }
    // Not loaded yet: OBS.app/Contents/MacOS/OBS keeps FFmpeg in Contents/Frameworks.
    if (const char *main = _dyld_get_image_name(0)) {
        std::string path(main);
        const auto slash = path.rfind('/');
        if (slash != std::string::npos) {
            path = path.substr(0, slash) + "/../Frameworks/" + name;
            if (Library library = dlopen(path.c_str(), RTLD_LAZY | RTLD_LOCAL)) return library;
        }
    }
#else
    if (loaded_only) return dlopen(name.c_str(), RTLD_LAZY | RTLD_LOCAL | RTLD_NOLOAD);
#endif
    return dlopen(name.c_str(), RTLD_LAZY | RTLD_LOCAL);
}
std::string library_name(const char *base, int major) {
#if defined(__APPLE__)
    return std::string("lib") + base + "." + std::to_string(major) + ".dylib";
#else
    return std::string("lib") + base + ".so." + std::to_string(major);
#endif
}
#endif

template <typename T> bool bind(T &target, Library library, const char *name) {
    target = reinterpret_cast<T>(find_symbol(library, name));
    return target != nullptr;
}
bool bind_all(FFmpeg &f, Library codec, Library util) {
    return bind(f.find_decoder_by_name, codec, "avcodec_find_decoder_by_name") &&
        bind(f.alloc_context3, codec, "avcodec_alloc_context3") && bind(f.open2, codec, "avcodec_open2") &&
        bind(f.send_packet, codec, "avcodec_send_packet") && bind(f.receive_frame, codec, "avcodec_receive_frame") &&
        bind(f.flush_buffers, codec, "avcodec_flush_buffers") && bind(f.free_context, codec, "avcodec_free_context") &&
        bind(f.packet_alloc, codec, "av_packet_alloc") && bind(f.packet_free, codec, "av_packet_free") &&
        bind(f.new_packet, codec, "av_new_packet") && bind(f.packet_unref, codec, "av_packet_unref") &&
        bind(f.codec_version, codec, "avcodec_version") && bind(f.frame_alloc, util, "av_frame_alloc") &&
        bind(f.frame_free, util, "av_frame_free") && bind(f.frame_unref, util, "av_frame_unref") &&
        bind(f.opt_set, util, "av_opt_set") && bind(f.opt_get_int, util, "av_opt_get_int") &&
        bind(f.strerror, util, "av_strerror") && bind(f.util_version, util, "avutil_version");
}
FFmpeg load() {
    FFmpeg f;
    for (bool loaded_only : {true, false}) {
        for (const auto &v : versions) {
            const auto codec_name = library_name("avcodec", v[0]), util_name = library_name("avutil", v[1]);
            Library util = open_library(util_name, loaded_only);
            if (!util) continue;
            Library codec = open_library(codec_name, loaded_only);
            // Libraries stay loaded for the life of the process.
            if (!codec || !bind_all(f, codec, util)) continue;
            if (int(f.codec_version() >> 16) != v[0] || int(f.util_version() >> 16) != v[1]) continue;
            f.ok = true;
            f.description = "FFmpeg " + codec_name + " / " + util_name;
            return f;
        }
    }
    f = {};
    f.description = "FFmpeg's libavcodec was not found (OBS normally provides it).";
    return f;
}
const FFmpeg &ffmpeg() {
    static const FFmpeg instance = load();
    return instance;
}
std::string describe(int code) {
    char text[128]{};
    if (ffmpeg().strerror && ffmpeg().strerror(code, text, sizeof text) == 0) return text;
    return "error " + std::to_string(code);
}

// Planar 4:2:0 to RGBA with the stream's matrix and range (the same RGBA path as JPEG/PNG).
void convert(const FrameHead &f, bool full_range, int64_t colorspace, QImage &out) {
    double kr = 0.299, kb = 0.114; // BT.601
    const bool hd = f.width >= 1280 || f.height > 576;
    if (colorspace == 1 || colorspace == 7 || (colorspace == 2 && hd)) { kr = 0.2126; kb = 0.0722; }
    else if (colorspace == 9 || colorspace == 10) { kr = 0.2627; kb = 0.0593; }
    const double kg = 1.0 - kr - kb;
    const double ys = full_range ? 1.0 : 255.0 / 219.0, cs = full_range ? 1.0 : 255.0 / 224.0;
    const int yo = full_range ? 0 : 16;
    auto fixed = [](double v) { return int(v * 65536.0 + (v < 0 ? -0.5 : 0.5)); };
    const int y_mul = fixed(ys), r_v = fixed(2 * (1 - kr) * cs), b_u = fixed(2 * (1 - kb) * cs),
        g_u = fixed(2 * kb * (1 - kb) / kg * cs), g_v = fixed(2 * kr * (1 - kr) / kg * cs);
    auto clamp = [](int v) { return uint8_t(v < 0 ? 0 : v > 255 ? 255 : v); };
    for (int y = 0; y < f.height; ++y) {
        const uint8_t *py = f.data[0] + ptrdiff_t(y) * f.linesize[0];
        const uint8_t *pu = f.data[1] + ptrdiff_t(y >> 1) * f.linesize[1];
        const uint8_t *pv = f.data[2] + ptrdiff_t(y >> 1) * f.linesize[2];
        uint8_t *dst = out.scanLine(y);
        for (int x = 0; x < f.width; ++x) {
            const int l = (int(py[x]) - yo) * y_mul + 32768, u = int(pu[x >> 1]) - 128, v = int(pv[x >> 1]) - 128;
            dst[0] = clamp((l + r_v * v) >> 16);
            dst[1] = clamp((l - g_u * u - g_v * v) >> 16);
            dst[2] = clamp((l + b_u * u) >> 16);
            dst[3] = 255;
            dst += 4;
        }
    }
}
}

bool h264_decoder_available(std::string *description) {
    if (description) *description = ffmpeg().description;
    return ffmpeg().ok;
}
H264Decoder::~H264Decoder() { reset(); }
void H264Decoder::reset() {
    if (!context_ && !frame_ && !packet_) { sps_.clear(); return; }
    const auto &api = ffmpeg();
    if (frame_) api.frame_free(&frame_);
    if (packet_) api.packet_free(&packet_);
    if (context_) api.free_context(&context_);
    frame_ = packet_ = context_ = nullptr;
    sps_.clear();
}
void H264Decoder::flush() {
    if (context_) ffmpeg().flush_buffers(context_);
}
bool H264Decoder::open(std::string &error) {
    const auto &api = ffmpeg();
    if (!api.ok) { error = api.description; return false; }
    const void *codec = api.find_decoder_by_name("h264");
    if (!codec) { error = "This FFmpeg has no H.264 decoder."; return false; }
    context_ = api.alloc_context3(codec);
    if (!context_) { error = "Cannot create the H.264 decoder."; return false; }
    // No B-frames in VM Remote's stream: show each picture as soon as it is decoded.
    // Reject damaged frames instead of showing a concealed frame as a good reference.
    if (api.opt_set(context_, "flags", "+low_delay", 0) < 0 ||
        api.opt_set(context_, "max_pixels", std::to_string(max_pixels).c_str(), 0) < 0 ||
        api.opt_set(context_, "err_detect", "explode", 0) < 0 ||
        api.opt_set(context_, "threads", "1", 0) < 0) {
        error = "Cannot configure the H.264 decoder.";
        reset();
        return false;
    }
    const int result = api.open2(context_, codec, nullptr);
    packet_ = api.packet_alloc(); frame_ = api.frame_alloc();
    if (result < 0 || !packet_ || !frame_) {
        error = "Cannot open the H.264 decoder: " + describe(result);
        reset();
        return false;
    }
    return true;
}
H264Decoder::Result H264Decoder::decode(const uint8_t *data, size_t size, const H264Units &units, QImage &rgba, std::string &error) {
    const auto &api = ffmpeg();
    if (!api.ok) { error = api.description; return Result::error; }
    if (size > size_t(INT_MAX)) { error = "H.264 picture is too large."; return Result::error; }
    if ((!units.idr && !units.slice) || (units.idr && (!units.sps || !units.pps))) {
        error = "Incomplete H.264 picture or key frame.";
        return Result::error;
    }
    if (units.sps && units.sps_bytes != sps_) {
        // New stream parameters (e.g. the phone turned): start a fresh decoder.
        reset();
        sps_ = units.sps_bytes;
    }
    if (!context_ && !open(error)) return Result::error;
    // av_new_packet reserves and zeroes FFmpeg's required bitstream padding.
    int code = api.new_packet(packet_, static_cast<int>(size));
    if (code < 0) { error = "Cannot allocate an H.264 packet: " + describe(code); return Result::error; }
    std::memcpy(static_cast<PacketHead *>(packet_)->data, data, size);
    code = api.send_packet(context_, packet_);
    api.packet_unref(packet_);
    // The receive loop drains every packet. Never silently discard a rejected reference.
    if (code < 0) { error = "H.264 decoder rejected the picture: " + describe(code); return Result::error; }
    Result result = Result::no_picture;
    for (;;) {
        code = api.receive_frame(context_, frame_);
        if (code == averror_eagain || code == averror_eof) break;
        if (code < 0) { error = "H.264 decoding failed: " + describe(code); return Result::error; }
        const auto &f = *static_cast<const FrameHead *>(frame_);
        if (f.format != pix_fmt_yuv420p && f.format != pix_fmt_yuvj420p) {
            error = "Only 8-bit 4:2:0 H.264 is supported."; result = Result::error;
        } else if (f.width <= 0 || f.height <= 0 || f.width > max_side || f.height > max_side ||
            int64_t(f.width) * f.height > max_pixels) {
            error = "Video image exceeds the 4K limit or has an invalid header."; result = Result::error;
        } else {
            int64_t range = 0, colorspace = 2;
            api.opt_get_int(context_, "color_range", 0, &range);
            api.opt_get_int(context_, "colorspace", 0, &colorspace);
            QImage image(f.width, f.height, QImage::Format_RGBA8888);
            if (image.isNull()) { error = "Image conversion failed."; result = Result::error; }
            else {
                convert(f, f.format == pix_fmt_yuvj420p || range == 2, colorspace, image);
                rgba = std::move(image);
                result = Result::picture;
            }
        }
        api.frame_unref(frame_);
    }
    return result;
}
}
