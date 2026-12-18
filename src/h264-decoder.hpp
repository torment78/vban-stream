// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include <QImage>
#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>
namespace vban {
// What a complete VBAN-Frame picture holds, told apart by its first bytes.
enum class PictureKind { other, jpeg, png, h264 };
PictureKind picture_kind(const uint8_t *, size_t);

// NAL unit types found in one H.264 access unit (Annex B).
struct H264Units {
    bool idr = false, sps = false, pps = false, slice = false;
    std::vector<uint8_t> sps_bytes; // first SPS, without its start code
};
H264Units scan_h264(const uint8_t *, size_t);

// FFmpeg's h264 decoder, taken at run time from the libavcodec/libavutil that OBS
// already loads (FFmpeg 6, 7 or 8), so one plugin binary works with every supported OBS.
bool h264_decoder_available(std::string *description = nullptr);

class H264Decoder {
public:
    enum class Result { picture, no_picture, error };
    H264Decoder() = default;
    H264Decoder(const H264Decoder &) = delete;
    H264Decoder &operator=(const H264Decoder &) = delete;
    ~H264Decoder();
    // Feeds one whole access unit. A new SPS (another picture size) sets the decoder up again.
    Result decode(const uint8_t *, size_t, const H264Units &, QImage &rgba, std::string &error);
    // Drops reference pictures, e.g. after a lost picture, before the next key frame.
    void flush();
    // Frees the decoder; the next unit creates a new one.
    void reset();
    bool active() const { return context_ != nullptr; }
private:
    bool open(std::string &error);
    void *context_ = nullptr, *packet_ = nullptr, *frame_ = nullptr;
    std::vector<uint8_t> sps_;
};
}
