// SPDX-License-Identifier: GPL-2.0-or-later
#include "socket-platform.hpp"
#include "receiver.hpp"
#include "video-receiver.hpp"
#include "h264-decoder.hpp"
#include <QCoreApplication>
#ifdef _WIN32
#include <QDir>
#include <windows.h>
#endif
#include <QFile>
#include <QBuffer>
#include <QImageReader>
#include <algorithm>
#include <chrono>
#include <cstring>
#include <iostream>
#include <stdexcept>
#include <thread>
using namespace vban;
static void check(bool value, const char *message) { if (!value) throw std::runtime_error(message); }
static uint64_t now() { return uint64_t(std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::steady_clock::now().time_since_epoch()).count()); }
static std::vector<uint8_t> fragment(uint32_t frame, uint16_t index, uint8_t flags, const QByteArray &payload, const char *name = "VIDEO1") {
    std::vector<uint8_t> p(28 + static_cast<size_t>(payload.size()));
    std::memcpy(p.data(), "VBAN", 4); p[4] = 0x89; p[5] = uint8_t(index); p[6] = uint8_t(index >> 8); p[7] = flags;
    std::memcpy(p.data()+8, name, std::strlen(name));
    for (unsigned i=0;i<4;++i) p[24+i] = uint8_t(frame >> (8*i));
    std::memcpy(p.data()+28, payload.constData(), static_cast<size_t>(payload.size())); return p;
}
static std::vector<std::vector<uint8_t>> frame_packets(uint32_t frame, const QByteArray &bytes, const char *name = "VIDEO1") {
    std::vector<std::vector<uint8_t>> result;
    for (qsizetype offset = 0; offset < bytes.size(); offset += 1436) {
        const auto part = bytes.mid(offset, 1436);
        uint8_t flags = offset == 0 ? 1 : 2;
        if (offset + part.size() == bytes.size()) flags = offset == 0 ? 5 : 4;
        result.push_back(fragment(frame, static_cast<uint16_t>(result.size()), flags, part, name));
    }
    return result;
}
static QByteArray image_bytes(const char *format, QRgb color, bool noisy = false) {
    QImage image(320, 180, QImage::Format_RGB32); image.fill(color);
    if (noisy) for (int y=0;y<image.height();++y) for(int x=0;x<image.width();++x)
        image.setPixel(x,y,qRgb((x*13+y*19)%256,(x*29+y*7)%256,(x*31+y*11)%256));
    QByteArray bytes; QBuffer buffer(&bytes); buffer.open(QIODevice::WriteOnly);
    check(image.save(&buffer,format,95),"JPEG and PNG image codecs must be available"); return bytes;
}
// Access units as VM Remote sends them: SPS+PPS+IDR (key frame) or one non-IDR slice.
static std::vector<QByteArray> h264_units(const QString &path = ":/h264/vm-remote.h264", size_t expected = 11) {
    QFile file(path); check(file.open(QIODevice::ReadOnly),"Open H.264 recording");
    const auto b=file.readAll(); std::vector<qsizetype> starts;
    for(qsizetype i=0;i+3<b.size();++i) if(!b[i]&&!b[i+1]&&b[i+2]==1){
        const int type=uint8_t(b[i+3])&0x1f;
        if(type==7||type==1) starts.push_back(i>0&&!b[i-1]?i-1:i);
    }
    starts.push_back(b.size()); std::vector<QByteArray> units;
    for(size_t i=0;i+1<starts.size();++i) units.push_back(b.mid(starts[i],starts[i+1]-starts[i]));
    check(units.size()==expected,"Unexpected H.264 recording size"); return units;
}
static void h264_unit_tests(const std::vector<QByteArray> &u) {
    check(picture_kind(reinterpret_cast<const uint8_t*>(u[0].constData()),size_t(u[0].size()))==PictureKind::h264,"4-byte start code is H.264");
    const uint8_t short_code[]{0,0,1,0x41,0x9a}, jpeg[]{0xff,0xd8,0xff,0xe0}, png[]{0x89,'P','N','G',13,10,26,10};
    check(picture_kind(short_code,sizeof short_code)==PictureKind::h264,"3-byte start code is H.264");
    check(picture_kind(jpeg,sizeof jpeg)==PictureKind::jpeg && picture_kind(png,sizeof png)==PictureKind::png,"JPEG/PNG signatures");
    auto key=scan_h264(reinterpret_cast<const uint8_t*>(u[0].constData()),size_t(u[0].size()));
    check(key.sps&&key.pps&&key.idr&&!key.sps_bytes.empty(),"Key frame unit has SPS, PPS and IDR");
    auto delta=scan_h264(reinterpret_cast<const uint8_t*>(u[1].constData()),size_t(u[1].size()));
    check(delta.slice&&!delta.idr&&!delta.sps,"Delta unit is one non-IDR slice");
    auto tall=scan_h264(reinterpret_cast<const uint8_t*>(u[4].constData()),size_t(u[4].size()));
    check(tall.idr&&tall.sps_bytes!=key.sps_bytes,"Turned phone sends a new SPS");
}
static void parser_tests() {
    FrameAssembler a;
    auto first=fragment(10,0,1,"abc"), last=fragment(10,1,4,"def");
    check(!a.push(first.data(),first.size(),1),"First fragment must not display partial frame");
    auto complete=a.push(last.data(),last.size(),2);
    check(complete && std::string(complete->begin(),complete->end())=="abcdef","Official header reassembles ordered fragments");
    check(!a.push(last.data(),last.size(),3),"Duplicate completed frame ignored");
    auto single=fragment(11,0,5,"one");
    check(a.push(single.data(),single.size(),4).has_value(),"Combined start/end single packet");
    first=fragment(12,0,1,"first"); last=fragment(12,2,4,"last");
    a.push(first.data(),first.size(),5);
    check(!a.push(last.data(),last.size(),6),"Packet loss must discard entire frame");
    single=fragment(13,0,5,"new");
    check(a.push(single.data(),single.size(),7).has_value(),"Next frame recovers after loss");
    first=fragment(14,0,1,"first"); last=fragment(14,1,6,"last");
    a.push(first.data(),first.size(),8); a.push(first.data(),first.size(),9);
    check(a.push(last.data(),last.size(),10).has_value(),"Duplicate start and continue/end compatibility");
    first=fragment(15,0,1,"first"); a.push(first.data(),first.size(),11);
    a.expire(frame_timeout_ns+12);
    check(a.counters().incomplete>=2,"Partial frame times out");
    single=fragment(1,0,5,"restart");
    check(a.push(single.data(),single.size(),frame_timeout_ns+13).has_value(),"Sender restart recovers after quiet period");
    FrameAssembler reordered;
    first=fragment(20,0,1,"new");last=fragment(20,1,4,"image");
    reordered.push(first.data(),first.size(),20);
    auto old=fragment(19,0,1,"old");reordered.push(old.data(),old.size(),21);
    complete=reordered.push(last.data(),last.size(),22);
    check(complete && std::string(complete->begin(),complete->end())=="newimage","Delayed old start cannot cancel a newer image");
    FrameAssembler wrap;
    for (auto sequence : {0xfffffffeU,0xffffffffU,0U,1U}) {
        single=fragment(sequence,0,5,"wrap"); check(wrap.push(single.data(),single.size(),100).has_value(),"Frame counter wrap");
    }
    FrameAssembler limits;
    auto invalid=fragment(2,0,0x15,"bad");
    check(!limits.push(invalid.data(),invalid.size(),1),"Reject reserved image subtype");
    invalid=fragment(2,1,5,"bad");check(!limits.push(invalid.data(),invalid.size(),2),"Reject nonzero starting packet index");
    invalid=fragment(2,0,5,QByteArray(1437,'x'));check(!limits.push(invalid.data(),invalid.size(),3),"Reject oversized datagram");
    invalid=fragment(2,0,5,"bad");invalid[4]=3;check(!limits.push(invalid.data(),invalid.size(),4),"Audio cannot become a video frame");
    auto block=QByteArray(1436,'x');
    for(size_t i=0;i<=max_image_bytes/1436+1;++i) {
        const auto p=fragment(3,static_cast<uint16_t>(i),i==0?1:2,block);
        check(!limits.push(p.data(),p.size(),5),"Oversized frame never completes");
    }
    check(limits.counters().invalid>=5,"Reassembly memory limit is enforced");
}
int main(int argc,char **argv) {
 try {
    QCoreApplication app(argc,argv);
#ifdef _WIN32
    // This test executable is outside the OBS bin directory.
    const auto sdk = qEnvironmentVariable("VBAN_TEST_FFMPEG_DIR",
        QStringLiteral(VBAN_TEST_FFMPEG_DIR));
    const auto libs = QDir::toNativeSeparators(sdk).toStdWString();
    check(AddDllDirectory(libs.c_str()) != nullptr, "Register FFmpeg test directory");
#endif
    parser_tests();
    check(net::startup()==0,"Network startup");
    auto socket=::socket(AF_INET,SOCK_DGRAM,IPPROTO_UDP);
    check(socket!=net::invalid,"UDP sender");
    sockaddr_in destination{};destination.sin_family=AF_INET;destination.sin_addr.s_addr=htonl(INADDR_LOOPBACK);
    auto reserve=::socket(AF_INET,SOCK_DGRAM,IPPROTO_UDP);
    check(bind(reserve,reinterpret_cast<sockaddr*>(&destination),sizeof(destination))==0,"Reserve test port");
    net::Length len=sizeof(destination);getsockname(reserve,reinterpret_cast<sockaddr*>(&destination),&len);net::close(reserve);
    auto video=std::make_shared<VideoReceiver>(now);
    Receiver receiver(now,{},video);Config cfg;cfg.port=ntohs(destination.sin_port);
    cfg.videos[0]={true,"Mixer","127.0.0.1","VIDEO1"};cfg.videos[1]={true,"Screen","127.0.0.1","VIDEO2"};
    cfg.sender_ip="127.0.0.1";cfg.slots[0]={true,"Same-name audio","","VIDEO1"};
    std::string error;check(receiver.configure(cfg,error),error.c_str());
    auto send=[&](const std::vector<uint8_t> &p){check(sendto(socket,reinterpret_cast<const char*>(p.data()),static_cast<int>(p.size()),0,reinterpret_cast<sockaddr*>(&destination),sizeof(destination))==int(p.size()),"Send complete datagram");};
    auto send_image=[&](uint32_t seq,const QByteArray &bytes,const char *name){
        const auto packets=frame_packets(seq,bytes,name);
        for(size_t i=0;i<packets.size();++i){send(packets[i]);if(i%32==0)std::this_thread::sleep_for(std::chrono::milliseconds(1));}
    };
    auto wait=[&](auto predicate,const char *message){const auto end=now()+3000000000ULL;while(!predicate()&&now()<end)std::this_thread::sleep_for(std::chrono::milliseconds(5));check(predicate(),message);};
    if (argc == 3) {
        // Full VM Remote recordings remain external. Replay both simultaneously at 30 fps.
        const auto wide = h264_units(app.arguments().at(1), 249);
        const auto turned = h264_units(app.arguments().at(2), 503);
        std::string backend;
        if (!h264_decoder_available(&backend)) throw std::runtime_error(backend);
        std::cout << "Replaying with " << backend << "\n";
        const auto start = std::chrono::steady_clock::now();
        uint64_t last_serial = 0;
        bool recovering = false, recovered = false;
        int changes = 0, last_width = 0;
        for (size_t i = 0; i < turned.size(); ++i) {
            std::this_thread::sleep_until(start + std::chrono::microseconds(i * 1000000 / 30));
            const auto seq = uint32_t(i + 1);
            if (i < wide.size()) send_image(seq,wide[i],"VIDEO1");
            send_image(seq,turned[i],"VIDEO2");
            wait([&]{return video->status(1).packets.completed == seq;}, "All replay packets received");
            if (i < wide.size()) {
                const auto a = video->status(0);
                check(a.decoded == seq && a.width == 1280 && a.height == 720 && a.format == "H.264",
                    "All pictures of clean recording decoded at 1280x720");
            }
            const auto b = video->status(1);
            const auto snap = video->snapshot(1);
            check(b.receiving && b.format == "H.264" && snap.image.format() == QImage::Format_RGBA8888,
                "Native RGBA image remains visible throughout replay");
            const bool tall = i >= 314 && i < 415;
            check(snap.image.size() == (tall ? QSize(720,1280) : QSize(1280,720)), "Unexpected rotation size");
            if (b.width != last_width) {
                last_width = b.width;
                ++changes;
                std::cout << "Picture " << seq << " size " << b.width << " x " << b.height << "\n";
            }
            if (!b.error.empty()) {
                if (!recovering) std::cout << "Rejected damaged picture " << seq << ": " << b.error << "\n";
                check(last_serial == snap.serial, "Damaged references must never replace the last good picture");
                recovering = true;
            } else if (recovering) {
                const auto unit = scan_h264(reinterpret_cast<const uint8_t*>(turned[i].constData()),size_t(turned[i].size()));
                check(unit.idr && snap.serial != last_serial, "Recovery at a key frame");
                std::cout << "Recovered at picture " << seq << "\n";
                recovered = true;
                recovering = false;
            }
            last_serial = snap.serial;
        }
        for (size_t slot = 0; slot < 2; ++slot) {
            const auto s = video->status(slot);
            std::cout << "Video " << slot+1 << " pictures=" << s.packets.completed << " decoded=" << s.decoded
                << " rejected=" << s.decode_errors << " skipped=" << s.h264_skipped
                << " incomplete=" << s.packets.incomplete << " queue drops=" << s.queue_drops << "\n";
            check(!s.packets.incomplete && !s.queue_drops && !s.packets.invalid &&
                s.decoded + s.decode_errors + s.h264_skipped == s.packets.completed, "All replay pictures accounted for");
        }
        check(changes == 3 && recovered && !recovering && video->status(1).decode_errors == 1,
            "The rotating recording has one damaged picture and recovers");
        receiver.shutdown(); video->shutdown(); net::close(socket); net::cleanup();
        std::cout << "PASS: both complete VM Remote camera recordings over UDP.\n";
        return 0;
    }
    const auto png=image_bytes("PNG",qRgb(255,0,0)); const auto jpeg=image_bytes("JPEG",qRgb(0,0,255));
    send_image(1,png,"VIDEO1");send_image(1,jpeg,"VIDEO2");
    wait([&]{return video->status(0).decoded==1 && video->status(1).decoded==1;},"Two independent PNG/JPEG streams decode through real UDP");
    check(video->snapshot(0).image.pixelColor(10,10).red()>245,"PNG pixels reach video slot one");
    check(video->snapshot(1).image.pixelColor(10,10).blue()>245,"JPEG pixels reach video slot two");
    check(video->status(0).format=="PNG" && video->status(1).format=="JPEG","Formats detected automatically");
    check(receiver.status(0).counters.unsupported==0,"Video does not poison same-name audio receiver");
    const auto before=video->status(0).decoded;
    auto parts=frame_packets(2,image_bytes("PNG",qRgb(0,0,0),true));check(parts.size()>2,"Multi-packet loss fixture");
    for(size_t i=0;i<parts.size();++i)if(i!=1)send(parts[i]);
    std::this_thread::sleep_for(std::chrono::milliseconds(100));
    check(video->status(0).decoded==before,"Dropped fragment never displays corrupted image");
    send_image(3,jpeg,"VIDEO1");wait([&]{return video->status(0).decoded==before+1;},"Recovery and JPEG/PNG live switch");
    send_image(4,QByteArray("not an image"),"VIDEO1");wait([&]{return video->status(0).decode_errors==1;},"Corrupt complete image rejected safely");
    {   // H.264 from VM Remote on slot two, which shows a JPEG now.
        std::string ffmpeg;if (!h264_decoder_available(&ffmpeg)) throw std::runtime_error(ffmpeg);std::cout<<"H.264 decoder: "<<ffmpeg<<"\n";
        const auto u=h264_units();h264_unit_tests(u);
        auto s=[&]{return video->status(1);};
        const auto base=s().decoded;check(base==1&&s().decode_errors==0,"Slot two starts from its JPEG");
        auto send_unit=[&](uint32_t seq,const QByteArray &unit){send_image(seq,unit,"VIDEO2");};
        auto shows=[&](int w,int h,const char *message){
            const auto snap=video->snapshot(1);
            check(!snap.image.isNull()&&snap.image.width()==w&&snap.image.height()==h&&s().width==w&&s().height==h,message);};
        // Start in the middle of a stream: wait for a key frame, keep the last picture.
        send_unit(10,u[1]);wait([&]{return s().h264_skipped==1;},"H.264 delta before any key frame is skipped");
        check(s().decoded==base&&s().decode_errors==0&&s().format=="JPEG","Skipped unit keeps the last picture");shows(320,180,"Last JPEG stays");
        for(uint32_t i=0;i<4;++i)send_unit(11+i,u[i]);
        wait([&]{return s().decoded==base+4;},"Key frame and following H.264 units decode over UDP");
        check(s().format=="H.264"&&s().decode_errors==0&&s().h264_skipped==1,"Status shows H.264");shows(1280,720,"1280x720 H.264 picture");
        {
            const auto img=video->snapshot(1).image;int lo=255,hi=0;long sum=0;
            for(int y=0;y<img.height();y+=16)for(int x=0;x<img.width();x+=16){const auto c=img.pixelColor(x,y);const int l=(c.red()+c.green()+c.blue())/3;lo=std::min(lo,l);hi=std::max(hi,l);sum+=l;}
            check(img.pixelColor(0,0).alpha()==255&&hi-lo>40,"Decoded test picture has detail and is opaque");
            std::cout<<"H.264 picture luma range "<<lo<<"-"<<hi<<", mean "<<sum/((img.height()/16+1)*(img.width()/16+1))<<"\n";
        }
        // A lost picture (counter gap): skip deltas, keep the last picture, recover at the next key frame.
        send_unit(20,u[0]);send_unit(21,u[1]);wait([&]{return s().decoded==base+6;},"Key frame after a counter jump decodes");
        auto serial=video->snapshot(1).serial;
        send_unit(23,u[3]);send_unit(24,u[2]);wait([&]{return s().h264_skipped==3;},"Deltas after a lost picture are skipped");
        check(s().decoded==base+6&&video->snapshot(1).serial==serial&&s().decode_errors==0,"Last good picture kept during loss");
        send_unit(25,u[0]);wait([&]{return s().decoded==base+7;},"Recovery at the next key frame");
        // An incomplete picture (lost fragment) also waits for a key frame.
        send_unit(26,u[1]);wait([&]{return s().decoded==base+8;},"Delta after key frame decodes");
        auto parts=frame_packets(27,u[2],"VIDEO2");check(parts.size()>2,"Multi-packet H.264 unit");
        for(size_t i=0;i<parts.size();++i)if(i!=1)send(parts[i]);
        send_unit(28,u[3]);wait([&]{return s().h264_skipped==4;},"Delta after an incomplete picture is skipped");
        check(s().decoded==base+8&&s().packets.incomplete>=1,"Incomplete H.264 picture never shown");
        send_unit(29,u[0]);wait([&]{return s().decoded==base+9;},"Recovery after incomplete picture");
        // The phone turns: new SPS at a key frame, 720x1280, then back to 1280x720.
        for(uint32_t i=0;i<4;++i)send_unit(30+i,u[4+i]);
        wait([&]{return s().decoded==base+13;},"Tall stream decodes after new SPS");shows(720,1280,"Size change to 720x1280");
        for(uint32_t i=0;i<3;++i)send_unit(34+i,u[8+i]);
        wait([&]{return s().decoded==base+16;},"Wide stream decodes again");shows(1280,720,"Size change back to 1280x720");
        check(s().decode_errors==0,"No decode errors in a clean stream with size changes");
        // The user switches the phone between JPEG and H.264.
        send_unit(37,jpeg);wait([&]{return s().decoded==base+17&&s().format=="JPEG";},"H.264 to JPEG switch");shows(320,180,"JPEG after H.264");
        send_unit(38,u[9]);wait([&]{return s().h264_skipped==5;},"After JPEG, H.264 waits for a key frame");
        send_unit(39,u[8]);send_unit(40,u[9]);wait([&]{return s().decoded==base+19&&s().format=="H.264";},"JPEG to H.264 switch");shows(1280,720,"H.264 after JPEG");
        send_unit(41,png);wait([&]{return s().decoded==base+20&&s().format=="PNG";},"H.264 to PNG switch");
        // A broken key frame (slice names a PPS that cannot exist) is counted as a decode error.
        send_unit(42,u[8]);wait([&]{return s().decoded==base+21;},"Key frame before broken unit");
        const char broken[]{0,0,0,1,0x65,char(0xb0),0x09,0x6f,char(0xff),char(0xff),char(0xff),char(0xff)};
        serial=video->snapshot(1).serial;
        send_unit(43,QByteArray(broken,sizeof broken));wait([&]{return s().decode_errors==1;},"Broken H.264 key frame counted as decode error");
        check(video->snapshot(1).serial==serial&&!s().error.empty(),"Broken unit keeps the last picture and reports an error");
        send_unit(44,u[9]);wait([&]{return s().h264_skipped==6;},"After a decode error, deltas wait for a key frame");
        send_unit(45,u[8]);wait([&]{return s().decoded==base+22&&s().error.empty();},"Recovery after a decode error");
        std::cout<<"H.264: decoded "<<s().decoded-base<<", skipped "<<s().h264_skipped<<", decode errors "<<s().decode_errors<<"\n";
    }
    {
        const auto u = h264_units();
        cfg.videos[1].accept_h264 = false;
        check(receiver.configure(cfg,error),"Disable H.264 on Video 2");
        send_image(46,u[0],"VIDEO2");
        send_image(5,u[0],"VIDEO1");
        wait([&]{return video->status(1).h264_blocked && video->status(0).format=="H.264";},
            "Independent H.264 controls, including a live switch");
        check(video->snapshot(1).image.isNull() && !video->status(1).receiving &&
            video->status(1).decoded==0 && video->status(1).decode_errors==0, "Disabled H.264 bypasses decoder");
        send_image(47,jpeg,"VIDEO2");
        wait([&]{return video->status(1).format=="JPEG" && !video->status(1).h264_blocked;},
            "JPEG still decodes with H.264 off");
        send_image(48,png,"VIDEO2");
        wait([&]{return video->status(1).format=="PNG";},"PNG still decodes with H.264 off");
        cfg.videos[1].accept_h264 = true;
        check(receiver.configure(cfg,error),"Re-enable H.264 on Video 2");
        send_image(49,u[1],"VIDEO2");
        wait([&]{return video->status(1).h264_skipped==1;},"Re-enable waits for a key frame");
        send_image(50,u[0],"VIDEO2");
        send_image(6,u[1],"VIDEO1");
        wait([&]{return video->status(1).format=="H.264" && video->status(0).decoded==4;},
            "Two active H.264 decoders retain independent references");
    }
    const auto old_serial=video->snapshot(0).serial;send_image(7,png,"WRONG");std::this_thread::sleep_for(std::chrono::milliseconds(40));
    check(video->snapshot(0).serial==old_serial,"Unconfigured stream name ignored");
    auto badcfg=cfg;badcfg.videos[1]=cfg.videos[0];check(!receiver.configure(badcfg,error),"Duplicate stream rejected atomically");
    check(receiver.config().videos[1].stream_name=="VIDEO2","Rejected settings preserve routing");
    cfg.videos[0].enabled=false;check(receiver.configure(cfg,error),"Disable video");
    check(video->snapshot(0).image.isNull(),"Disable clears last image immediately");
    cfg.videos[0]={true,"New sender","127.0.0.2","VIDEO1"};check(receiver.configure(cfg,error),"Retarget sender");
    send_image(6,png,"VIDEO1");std::this_thread::sleep_for(std::chrono::milliseconds(50));
    check(video->status(0).decoded==0,"Sender IPv4 filter enforced");
    cfg.slots[0].enabled=false;cfg.videos[0].sender_ip="127.0.0.1";check(receiver.configure(cfg,error),"Video-only reception");
    send_image(7,png,"VIDEO1");wait([&]{return video->status(0).decoded==1;},"Listener stays open without audio slots");
    std::this_thread::sleep_for(std::chrono::milliseconds(3100));
    check(video->snapshot(0).image.isNull()&&!video->status(0).receiving,"Stale receiver releases picture and reports waiting");
    receiver.shutdown();video->shutdown();net::close(socket);net::cleanup();
    std::cout<<"PASS: VBAN-Frame fragmentation/loss/duplicates/wrap/limits, real UDP two-slot PNG/JPEG reception, H.264 (key frames, loss recovery, size change, format switching), sender/name filtering, live changes and shutdown.\n";return 0;
 }catch(const std::exception &e){std::cerr<<"Video tests failed: "<<e.what()<<"\n";return 1;}
}
