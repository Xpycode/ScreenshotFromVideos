// Headless self-check of the bundled media stack (direct-MKV plan, task 1.1).
//
// Runs as a constructor of the app executable, after dyld has loaded and initialized every
// dependent library and BEFORE main(), so neither NSApplication, SwiftUI nor Sparkle start.
// It does nothing unless the environment variable SFV_MEDIASTACK_SELFCHECK is exactly "1";
// then it prints a receipt to stdout and ends the process with _exit (0 = every required
// check passed, 1 otherwise). 01_Project/MediaStack/check.sh runs it in the Atlas helper.
//
// Output lines: "MEDIASTACK RESULT <key> <ok|fail> <detail>", "MEDIASTACK VERSION ...",
// "MEDIASTACK HOST ...", "MEDIASTACK SYMBOL <name> <image>", "MEDIASTACK IMAGE <i> <path>",
// "MEDIASTACK SUMMARY failures=<n>".

#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/avutil.h>
#include <libswscale/swscale.h>
#include <mpv/client.h>
#include <mpv/render.h>

#if !defined(MPV_RENDER_HAS_DRAWN_FRAME_INFO)
#error "the media stack headers lack the drawn-frame patch (MPV_RENDER_PARAM_DRAWN_FRAME_INFO)"
#endif

static int sfv_failures;

static void sfv_result(const char *key, int ok, const char *fmt, ...) __attribute__((format(printf, 3, 4)));
static void sfv_result(const char *key, int ok, const char *fmt, ...) {
    va_list ap;
    printf("MEDIASTACK RESULT %s %s ", key, ok ? "ok" : "fail");
    va_start(ap, fmt);
    vprintf(fmt, ap);
    va_end(ap);
    printf("\n");
    if (!ok) sfv_failures++;
}

static const char *sfv_image_of(const void *fn) {
    Dl_info di;
    if (fn && dladdr(fn, &di) && di.dli_fname) return di.dli_fname;
    return "?";
}

static void sfv_version3(char *out, size_t n, unsigned v) {
    snprintf(out, n, "%u.%u.%u", v >> 16, (v >> 8) & 0xFF, v & 0xFF);
}

static int sfv_is_lgpl21(const char *license) {
    return license && strcmp(license, "LGPL version 2.1 or later") == 0;
}

static void sfv_check_mpv(void) {
    unsigned long api = mpv_client_api_version();
    mpv_handle *mpv = mpv_create();
    sfv_result("mpv.create", mpv != NULL, "client_api=%lu.%lu", api >> 16, api & 0xFFFF);
    if (!mpv) return;
    // Nothing is read or played: no config, no terminal, no audio device, libmpv video output.
    const char *opts[][2] = {
        {"config", "no"}, {"terminal", "no"}, {"vo", "libmpv"}, {"ao", "null"},
        {"idle", "yes"}, {"input-default-bindings", "no"},
    };
    for (size_t i = 0; i < sizeof opts / sizeof opts[0]; i++) {
        int rc = mpv_set_option_string(mpv, opts[i][0], opts[i][1]);
        if (rc < 0) sfv_result("mpv.option", 0, "%s=%s -> %s", opts[i][0], opts[i][1], mpv_error_string(rc));
    }
    int rc = mpv_initialize(mpv);
    sfv_result("mpv.initialize", rc >= 0, "%s", mpv_error_string(rc));
    if (rc >= 0) {
        char *mv = mpv_get_property_string(mpv, "mpv-version");
        char *fv = mpv_get_property_string(mpv, "ffmpeg-version");
        printf("MEDIASTACK VERSION libmpv=\"%s\" client_api=%lu.%lu libmpv_ffmpeg=\"%s\"\n",
               mv ? mv : "?", api >> 16, api & 0xFFFF, fv ? fv : "?");
        sfv_result("mpv.version", mv && strcmp(mv, "mpv v0.42.0") == 0, "%s", mv ? mv : "?");
        sfv_result("same.ffmpeg", fv && strcmp(fv, av_version_info()) == 0,
                   "libmpv ffmpeg-version=%s app av_version_info=%s", fv ? fv : "?", av_version_info());
        mpv_free(mv);
        mpv_free(fv);

        // Software render context and the patched drawn-frame parameter before any file:
        // a patched libmpv always sets FILLED and reports "no picture".
        mpv_render_param create[] = {
            {MPV_RENDER_PARAM_API_TYPE, (void *)MPV_RENDER_API_TYPE_SW},
            {MPV_RENDER_PARAM_INVALID, NULL},
        };
        mpv_render_context *r = NULL;
        rc = mpv_render_context_create(&r, mpv, create);
        sfv_result("mpv.render_context.sw", rc >= 0, "%s", mpv_error_string(rc));
        if (r) {
            enum { W = 64, H = 48 };
            static unsigned char px[W * H * 4];
            int size[2] = {W, H}, block = 0;
            size_t stride = W * 4;
            mpv_render_drawn_frame_info drawn = {0};
            mpv_render_param p[] = {
                {MPV_RENDER_PARAM_SW_SIZE, size},
                {MPV_RENDER_PARAM_SW_FORMAT, "rgb0"},
                {MPV_RENDER_PARAM_SW_STRIDE, &stride},
                {MPV_RENDER_PARAM_SW_POINTER, px},
                {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block},
                {MPV_RENDER_PARAM_DRAWN_FRAME_INFO, &drawn},
                {MPV_RENDER_PARAM_INVALID, NULL},
            };
            rc = mpv_render_context_render(r, p);
            sfv_result("mpv.drawn_frame_info", rc >= 0 && drawn.flags == MPV_RENDER_DRAWN_FRAME_FILLED && drawn.frame_id == 0,
                       "rc=%d flags=0x%llx frame_id=%llu (want FILLED only: patched libmpv, no picture yet)",
                       rc, (unsigned long long)drawn.flags, (unsigned long long)drawn.frame_id);
            mpv_render_context_free(r);
        }
    }
    mpv_terminate_destroy(mpv);
}

__attribute__((constructor))
static void sfv_media_stack_self_check(void) {
    const char *gate = getenv("SFV_MEDIASTACK_SELFCHECK");
    if (!gate || strcmp(gate, "1") != 0) return;

    setvbuf(stdout, NULL, _IOLBF, 0);
    char exe[4096];
    uint32_t exesz = sizeof exe;
    if (_NSGetExecutablePath(exe, &exesz) != 0) strcpy(exe, "?");
#if defined(__arm64__)
    printf("MEDIASTACK HOST arch=arm64 exe=%s\n", exe);
#else
    printf("MEDIASTACK HOST arch=other exe=%s\n", exe);
#endif

    char vf[32], vc[32], vu[32], vs[32];
    sfv_version3(vf, sizeof vf, avformat_version());
    sfv_version3(vc, sizeof vc, avcodec_version());
    sfv_version3(vu, sizeof vu, avutil_version());
    sfv_version3(vs, sizeof vs, swscale_version());
    printf("MEDIASTACK VERSION ffmpeg=\"%s\" libavformat=%s libavcodec=%s libavutil=%s libswscale=%s\n",
           av_version_info(), vf, vc, vu, vs);
    printf("MEDIASTACK HOST ffmpeg_configuration %s\n", avformat_configuration());
    sfv_result("ffmpeg.version", strcmp(av_version_info(), "9.1") == 0, "%s", av_version_info());
    sfv_result("ffmpeg.license",
               sfv_is_lgpl21(avformat_license()) && sfv_is_lgpl21(avcodec_license()) &&
               sfv_is_lgpl21(avutil_license()) && sfv_is_lgpl21(swscale_license()),
               "avformat=\"%s\" avcodec=\"%s\" avutil=\"%s\" swscale=\"%s\"",
               avformat_license(), avcodec_license(), avutil_license(), swscale_license());
    const AVInputFormat *mkv = av_find_input_format("matroska");
    sfv_result("ffmpeg.demuxer.matroska", mkv != NULL, "%s", mkv ? mkv->name : "missing");
    const AVCodec *h264 = avcodec_find_decoder(AV_CODEC_ID_H264);
    sfv_result("ffmpeg.decoder.h264", h264 != NULL, "%s", h264 ? h264->name : "missing");

    sfv_check_mpv();

    // Loaded-image receipt: which file each entry point came from, then every image.
    printf("MEDIASTACK SYMBOL avformat_open_input %s\n", sfv_image_of((const void *)avformat_open_input));
    printf("MEDIASTACK SYMBOL avcodec_find_decoder %s\n", sfv_image_of((const void *)avcodec_find_decoder));
    printf("MEDIASTACK SYMBOL av_version_info %s\n", sfv_image_of((const void *)av_version_info));
    printf("MEDIASTACK SYMBOL sws_getContext %s\n", sfv_image_of((const void *)sws_getContext));
    printf("MEDIASTACK SYMBOL mpv_create %s\n", sfv_image_of((const void *)mpv_create));
    printf("MEDIASTACK SYMBOL mpv_render_context_render %s\n", sfv_image_of((const void *)mpv_render_context_render));
    uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) printf("MEDIASTACK IMAGE %u %s\n", i, _dyld_get_image_name(i));

    printf("MEDIASTACK SUMMARY failures=%d\n", sfv_failures);
    fflush(stdout);
    fflush(stderr);
    _exit(sfv_failures ? 1 : 0);
}
