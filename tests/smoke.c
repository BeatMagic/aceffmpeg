// Loads a finished build and checks what ACE Studio relies on: the version, the
// license, the codecs, and that MP3 and Opus survive an encode and a decode.
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/channel_layout.h>
#include <libavutil/opt.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CHECK(cond, ...) \
    do { if (!(cond)) { fprintf(stderr, "FAIL: " __VA_ARGS__); fputc('\n', stderr); exit(1); } } while (0)

static double drain(AVCodecContext *dec, AVFrame *frame, long *samples)
{
    double energy = 0;
    while (avcodec_receive_frame(dec, frame) == 0) {
        CHECK(frame->format == AV_SAMPLE_FMT_FLTP, "decoder gave sample format %d", frame->format);
        const float *data = (const float *)frame->data[0];
        for (int i = 0; i < frame->nb_samples; i++)
            energy += data[i] * data[i];
        *samples += frame->nb_samples;
    }
    return energy;
}

static void roundTrip(const char *encoder, const char *decoder)
{
    const int rate = 48000, seconds = 3;
    const AVCodec *codec = avcodec_find_encoder_by_name(encoder);
    CHECK(codec, "no encoder %s", encoder);
    AVCodecContext *enc = avcodec_alloc_context3(codec);
    enc->sample_rate = rate;
    enc->bit_rate = 192000;
    enc->time_base = (AVRational){1, rate};
    av_channel_layout_default(&enc->ch_layout, 2);
    enc->sample_fmt = strcmp(encoder, "libopus") ? AV_SAMPLE_FMT_FLTP : AV_SAMPLE_FMT_FLT;
    enc->flags |= AV_CODEC_FLAG_GLOBAL_HEADER;
    CHECK(avcodec_open2(enc, codec, NULL) == 0, "%s does not open", encoder);

    const AVCodec *decCodec = avcodec_find_decoder_by_name(decoder);
    CHECK(decCodec, "no decoder %s", decoder);
    AVCodecContext *dec = avcodec_alloc_context3(decCodec);
    AVCodecParameters *par = avcodec_parameters_alloc();
    avcodec_parameters_from_context(par, enc);
    avcodec_parameters_to_context(dec, par);
    dec->request_sample_fmt = AV_SAMPLE_FMT_FLTP;
    CHECK(avcodec_open2(dec, decCodec, NULL) == 0, "%s does not open", decoder);

    AVFrame *in = av_frame_alloc(), *out = av_frame_alloc();
    AVPacket *packet = av_packet_alloc();
    long position = 0, decoded = 0, bytes = 0;
    double energy = 0;
    for (int flushing = 0; !flushing;) {
        flushing = position >= (long)rate * seconds;
        if (!flushing) {
            in->nb_samples = enc->frame_size;
            in->format = enc->sample_fmt;
            in->sample_rate = rate;
            av_channel_layout_copy(&in->ch_layout, &enc->ch_layout);
            CHECK(av_frame_get_buffer(in, 0) == 0, "no frame buffer");
            for (int i = 0; i < in->nb_samples; i++) {
                float v = 0.5f * sinf(2 * (float)M_PI * 440 * (float)(position + i) / rate);
                if (enc->sample_fmt == AV_SAMPLE_FMT_FLTP)
                    ((float *)in->data[0])[i] = ((float *)in->data[1])[i] = v;
                else
                    ((float *)in->data[0])[2 * i] = ((float *)in->data[0])[2 * i + 1] = v;
            }
            in->pts = position;
            position += in->nb_samples;
        }
        CHECK(avcodec_send_frame(enc, flushing ? NULL : in) == 0, "%s refused a frame", encoder);
        av_frame_unref(in);
        while (avcodec_receive_packet(enc, packet) == 0) {
            bytes += packet->size;
            CHECK(avcodec_send_packet(dec, packet) == 0, "%s refused a packet", decoder);
            energy += drain(dec, out, &decoded);
            av_packet_unref(packet);
        }
    }
    avcodec_send_packet(dec, NULL);
    energy += drain(dec, out, &decoded);
    double rms = sqrt(energy / (decoded ? decoded : 1)), kbps = bytes * 8.0 / seconds / 1000;
    printf("%s -> %s: %ld samples, rms %.4f, %.0f kb/s\n", encoder, decoder, decoded, rms, kbps);
    CHECK(labs(decoded - position) < 5000, "%s lost audio: %ld of %ld samples", encoder, decoded, position);
    CHECK(fabs(rms - 0.3536) < 0.02, "%s changed the level", encoder);
    av_frame_free(&in); av_frame_free(&out); av_packet_free(&packet);
    avcodec_parameters_free(&par); avcodec_free_context(&enc); avcodec_free_context(&dec);
}

int main(int argc, char **argv)
{
    CHECK(argc == 2, "usage: smoke <ffmpeg version>");
    CHECK(!strcmp(av_version_info(), argv[1]), "this is FFmpeg %s, not %s", av_version_info(), argv[1]);
    CHECK(strstr(avcodec_license(), "LGPL"), "license is %s", avcodec_license());
    static const char *encoders[] = {"aac", "flac", "pcm_s16le", "pcm_s24le", "pcm_f32le",
#ifdef __APPLE__
        "h264_videotoolbox", "hevc_videotoolbox", "prores_videotoolbox",
#else
        "h264_mf", "hevc_mf",
#endif
    };
    for (size_t i = 0; i < sizeof(encoders) / sizeof(*encoders); i++)
        CHECK(avcodec_find_encoder_by_name(encoders[i]), "no encoder %s", encoders[i]);
    CHECK(avcodec_find_decoder_by_name("libdav1d"), "no libdav1d decoder");
    roundTrip("libmp3lame", "mp3float");
    roundTrip("libopus", "opus");

    // Everything the build carries, one per line, to compare two builds.
    void *it = NULL;
    for (const AVCodec *c; (c = av_codec_iterate(&it));)
        printf("codec %s %s\n", av_codec_is_encoder(c) ? "enc" : "dec", c->name);
    it = NULL;
    for (const AVInputFormat *f; (f = av_demuxer_iterate(&it));) printf("demuxer %s\n", f->name);
    it = NULL;
    for (const AVOutputFormat *f; (f = av_muxer_iterate(&it));) printf("muxer %s\n", f->name);
    it = NULL;
    for (const char *p; (p = avio_enum_protocols(&it, 0));) printf("protocol %s\n", p);
    puts("OK");
    return 0;
}
