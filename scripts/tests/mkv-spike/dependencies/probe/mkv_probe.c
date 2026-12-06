// Minimal loader probe for the direct-MKV spike (task 1.2).
//
// Initializes both API clients in one process:
//   * libmpv  : mpv_create / mpv_initialize, a software render context (required) and an
//               OpenGL render context on a headless CGL context (reported, not required).
//   * FFmpeg  : matroska demuxer, H.264 decoder (required), HEVC/AAC decoders (reported),
//               avformat_open_input on a tiny hand-built Matroska header written to a path
//               with spaces and non-ASCII characters (required), optional real MKV argument.
// Then dumps every loaded Mach-O image (the runtime loaded-image receipt) so a checker can
// prove libmpv and the probe resolved the same bundled libav* images.
//
// Usage: mkv-probe SCRATCH_DIR [optional.mkv]
// Output lines: "RESULT <key> <ok|fail|info> <detail>", "IMAGE <index> <path>", "SUMMARY ...".
// Exit status: 0 when every required check passed, 1 otherwise.

#include <dlfcn.h>
#include <errno.h>
#include <stdarg.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <unistd.h>

#include <OpenGL/OpenGL.h>

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/avutil.h>
#include <mpv/client.h>
#include <mpv/render.h>
#include <mpv/render_gl.h>

static int g_failures = 0;

static void result(const char *key, int ok, int required, const char *fmt, ...)
    __attribute__((format(printf, 4, 5)));
static void result(const char *key, int ok, int required, const char *fmt, ...) {
    va_list ap;
    printf("RESULT %s %s ", key, ok ? "ok" : (required ? "fail" : "info"));
    va_start(ap, fmt);
    vprintf(fmt, ap);
    va_end(ap);
    printf("\n");
    if (!ok && required) g_failures++;
}

// ---- tiny EBML writer (enough for an EBML header + Segment/Info/Tracks) -------------------
typedef struct { unsigned char buf[512]; size_t len; } Buf;
static void put(Buf *b, const void *p, size_t n) { memcpy(b->buf + b->len, p, n); b->len += n; }
static void put_id(Buf *b, unsigned id) {
    unsigned char t[4]; int n = id > 0xFFFFFF ? 4 : id > 0xFFFF ? 3 : id > 0xFF ? 2 : 1;
    for (int i = 0; i < n; i++) t[i] = (unsigned char)(id >> (8 * (n - 1 - i)));
    put(b, t, (size_t)n);
}
static void put_size(Buf *b, size_t sz) {  // 8-byte vint
    unsigned char t[8] = {0x01};
    for (int i = 1; i < 8; i++) t[i] = (unsigned char)(sz >> (8 * (7 - i)));
    put(b, t, 8);
}
static void el_uint(Buf *b, unsigned id, unsigned long long v) {
    unsigned char t[8]; int n = 8; while (n > 1 && ((v >> (8 * (n - 1))) & 0xFF) == 0) n--;
    for (int i = 0; i < n; i++) t[i] = (unsigned char)(v >> (8 * (n - 1 - i)));
    put_id(b, id); put_size(b, (size_t)n); put(b, t, (size_t)n);
}
static void el_str(Buf *b, unsigned id, const char *s) {
    put_id(b, id); put_size(b, strlen(s)); put(b, s, strlen(s));
}
static void el_master(Buf *b, unsigned id, const Buf *child) {
    put_id(b, id); put_size(b, child->len); put(b, child->buf, child->len);
}

static int write_tiny_mkv(const char *path) {
    Buf ebml = {0}, info = {0}, video = {0}, entry = {0}, tracks = {0}, seg = {0}, file = {0};
    el_uint(&ebml, 0x4286, 1); el_uint(&ebml, 0x42F7, 1); el_uint(&ebml, 0x42F2, 4);
    el_uint(&ebml, 0x42F3, 8); el_str(&ebml, 0x4282, "matroska");
    el_uint(&ebml, 0x4287, 4); el_uint(&ebml, 0x4285, 2);
    el_uint(&info, 0x2AD7B1, 1000000);           // TimestampScale
    el_str(&info, 0x4D80, "mkv-probe");          // MuxingApp
    el_str(&info, 0x5741, "mkv-probe");          // WritingApp
    el_uint(&video, 0xB0, 16); el_uint(&video, 0xBA, 16);  // PixelWidth/Height
    el_uint(&entry, 0xD7, 1);                    // TrackNumber
    el_uint(&entry, 0x73C5, 1);                  // TrackUID
    el_uint(&entry, 0x83, 1);                    // TrackType video
    el_str(&entry, 0x86, "V_MPEG4/ISO/AVC");     // CodecID
    el_master(&entry, 0xE0, &video);
    el_master(&tracks, 0xAE, &entry);
    // One Cluster with a single keyframe SimpleBlock (an access-unit delimiter NAL, 4-byte
    // length prefix) so the demuxer reaches a cluster instead of EOF while reading the header.
    Buf cluster = {0};
    const unsigned char block[] = {0x81, 0x00, 0x00, 0x80, 0x00, 0x00, 0x00, 0x02, 0x09, 0x10};
    el_uint(&cluster, 0xE7, 0);                  // Cluster Timestamp
    put_id(&cluster, 0xA3); put_size(&cluster, sizeof block); put(&cluster, block, sizeof block);
    el_master(&seg, 0x1549A966, &info);
    el_master(&seg, 0x1654AE6B, &tracks);
    el_master(&seg, 0x1F43B675, &cluster);
    el_master(&file, 0x1A45DFA3, &ebml);
    el_master(&file, 0x18538067, &seg);
    FILE *f = fopen(path, "wb");
    if (!f) return -1;
    size_t w = fwrite(file.buf, 1, file.len, f);
    fclose(f);
    return w == file.len ? 0 : -1;
}

static int ffmpeg_open(const char *key, const char *path, int required) {
    AVFormatContext *fc = NULL;
    const AVInputFormat *mkv = av_find_input_format("matroska");
    int rc = avformat_open_input(&fc, path, mkv, NULL);
    if (rc < 0) {
        char err[128]; av_strerror(rc, err, sizeof err);
        result(key, 0, required, "avformat_open_input(\"%s\") -> %d (%s)", path, rc, err);
        return 0;
    }
    rc = avformat_find_stream_info(fc, NULL);
    int vstreams = 0; const char *codec = "none";
    for (unsigned i = 0; i < fc->nb_streams; i++) {
        if (fc->streams[i]->codecpar->codec_type == AVMEDIA_TYPE_VIDEO) {
            vstreams++; codec = avcodec_get_name(fc->streams[i]->codecpar->codec_id);
        }
    }
    int ok = strstr(fc->iformat->name, "matroska") != NULL && vstreams >= 1;
    result(key, ok, required, "path=\"%s\" demuxer=%s streams=%u video=%d codec=%s find_stream_info=%d",
           path, fc->iformat->name, fc->nb_streams, vstreams, codec, rc);
    avformat_close_input(&fc);
    return ok;
}

static void *gl_proc(void *ctx, const char *name) {
    (void)ctx;
    static void *gl = NULL;
    if (!gl) gl = dlopen("/System/Library/Frameworks/OpenGL.framework/OpenGL", RTLD_LAZY | RTLD_LOCAL);
    return gl ? dlsym(gl, name) : NULL;
}

static const char *image_of(const void *fn) {
    Dl_info di;
    if (fn && dladdr(fn, &di) && di.dli_fname) return di.dli_fname;
    return "?";
}

int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: %s SCRATCH_DIR [file.mkv]\n", argv[0]); return 2; }
    setvbuf(stdout, NULL, _IOLBF, 0);

    // ---- host facts ---------------------------------------------------------------------
    int translated = 0; size_t tsz = sizeof translated;
    if (sysctlbyname("sysctl.proc_translated", &translated, &tsz, NULL, 0) != 0) translated = 0;
#if defined(__arm64__)
    const char *arch = "arm64";
#elif defined(__x86_64__)
    const char *arch = "x86_64";
#else
    const char *arch = "unknown";
#endif
    char exe[4096]; uint32_t exesz = sizeof exe;
    if (_NSGetExecutablePath(exe, &exesz) != 0) strcpy(exe, "?");
    printf("HOST arch_executed=%s translated=%d exe=%s\n", arch, translated, exe);

    // ---- FFmpeg (direct client) ---------------------------------------------------------
    printf("HOST ffmpeg av_version_info=%s avformat=%u avcodec=%u avutil=%u\n",
           av_version_info(), avformat_version(), avcodec_version(), avutil_version());
    printf("HOST ffmpeg_license avformat=\"%s\" avcodec=\"%s\" avutil=\"%s\"\n",
           avformat_license(), avcodec_license(), avutil_license());
    printf("HOST ffmpeg_configuration %s\n", avformat_configuration());
    const AVInputFormat *mkv = av_find_input_format("matroska");
    result("ffmpeg.demuxer.matroska", mkv != NULL, 1, "%s", mkv ? mkv->name : "missing");
    const AVCodec *h264 = avcodec_find_decoder(AV_CODEC_ID_H264);
    result("ffmpeg.decoder.h264", h264 != NULL, 1, "%s", h264 ? h264->name : "missing");
    const AVCodec *hevc = avcodec_find_decoder(AV_CODEC_ID_HEVC);
    result("ffmpeg.decoder.hevc", hevc != NULL, 0, "%s", hevc ? hevc->name : "missing");
    const AVCodec *aac = avcodec_find_decoder(AV_CODEC_ID_AAC);
    result("ffmpeg.decoder.aac", aac != NULL, 0, "%s", aac ? aac->name : "missing");

    char dir[4096], path[4096];
    snprintf(dir, sizeof dir, "%s/probe input äöü", argv[1]);
    mkdir(dir, 0755);
    snprintf(path, sizeof path, "%s/tiny header ✓.mkv", dir);
    if (write_tiny_mkv(path) != 0) result("ffmpeg.open.tiny", 0, 1, "cannot write %s (%s)", path, strerror(errno));
    else ffmpeg_open("ffmpeg.open.tiny", path, 1);
    if (argc > 2) ffmpeg_open("ffmpeg.open.arg", argv[2], 1);

    // ---- libmpv (player client) -------------------------------------------------------
    unsigned long api = mpv_client_api_version();
    printf("HOST mpv client_api=%lu.%lu\n", api >> 16, api & 0xFFFF);
    mpv_handle *mpv = mpv_create();
    result("mpv.create", mpv != NULL, 1, "%p", (void *)mpv);
    if (mpv) {
        // No user config, scripts, ytdl, or terminal; libmpv video output for the render API.
        const char *opts[][2] = {
            {"config", "no"}, {"terminal", "no"}, {"vo", "libmpv"}, {"ao", "null"},
            {"idle", "yes"}, {"input-default-bindings", "no"},
        };
        for (size_t i = 0; i < sizeof opts / sizeof opts[0]; i++) {
            int rc = mpv_set_option_string(mpv, opts[i][0], opts[i][1]);
            if (rc < 0) result("mpv.option", 0, 1, "%s=%s -> %s", opts[i][0], opts[i][1], mpv_error_string(rc));
        }
        // Scripting and ytdl hooks are compiled out of this build (lua/javascript disabled);
        // "option not found" here is the expected, desired outcome.
        const char *absent[] = {"load-scripts", "ytdl"};
        for (size_t i = 0; i < sizeof absent / sizeof absent[0]; i++) {
            int rc = mpv_set_option_string(mpv, absent[i], "no");
            result("mpv.option_absent", rc == MPV_ERROR_OPTION_NOT_FOUND, 0, "%s -> %s",
                   absent[i], rc < 0 ? mpv_error_string(rc) : "accepted");
        }
        int rc = mpv_initialize(mpv);
        result("mpv.initialize", rc >= 0, 1, "%s", mpv_error_string(rc));
        char *mv = mpv_get_property_string(mpv, "mpv-version");
        char *fv = mpv_get_property_string(mpv, "ffmpeg-version");
        printf("HOST mpv mpv-version=%s ffmpeg-version=%s\n", mv ? mv : "?", fv ? fv : "?");
        result("same.ffmpeg_version", fv && strcmp(fv, av_version_info()) == 0, 1,
               "mpv ffmpeg-version=%s probe av_version_info=%s", fv ? fv : "?", av_version_info());
        mpv_free(mv); mpv_free(fv);

        // Software render context: proves the render API without any GPU/window.
        mpv_render_param sw[] = {
            {MPV_RENDER_PARAM_API_TYPE, (void *)MPV_RENDER_API_TYPE_SW},
            {MPV_RENDER_PARAM_INVALID, NULL},
        };
        mpv_render_context *rsw = NULL;
        rc = mpv_render_context_create(&rsw, mpv, sw);
        result("mpv.render_context.sw", rc >= 0, 1, "%s", mpv_error_string(rc));
        if (rsw) mpv_render_context_free(rsw);

        // OpenGL render context on a headless (no drawable) CGL context: informational.
        CGLPixelFormatAttribute attrs[] = {
            kCGLPFAOpenGLProfile, (CGLPixelFormatAttribute)kCGLOGLPVersion_3_2_Core,
            kCGLPFAAccelerated, kCGLPFAAllowOfflineRenderers, (CGLPixelFormatAttribute)0};
        CGLPixelFormatObj pix = NULL; GLint npix = 0; CGLContextObj cgl = NULL;
        CGLError ce = CGLChoosePixelFormat(attrs, &pix, &npix);
        if (ce == kCGLNoError && pix) ce = CGLCreateContext(pix, NULL, &cgl);
        if (ce == kCGLNoError && cgl) {
            CGLSetCurrentContext(cgl);
            mpv_opengl_init_params gip = {.get_proc_address = gl_proc, .get_proc_address_ctx = NULL};
            mpv_render_param gp[] = {
                {MPV_RENDER_PARAM_API_TYPE, (void *)MPV_RENDER_API_TYPE_OPENGL},
                {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, &gip},
                {MPV_RENDER_PARAM_INVALID, NULL},
            };
            mpv_render_context *rgl = NULL;
            rc = mpv_render_context_create(&rgl, mpv, gp);
            result("mpv.render_context.opengl", rc >= 0, 0, "%s (headless CGL 3.2 core)", mpv_error_string(rc));
            if (rgl) mpv_render_context_free(rgl);
            CGLSetCurrentContext(NULL);
            CGLDestroyContext(cgl);
        } else {
            result("mpv.render_context.opengl", 0, 0, "CGL context unavailable: %s", CGLErrorString(ce));
        }
        if (pix) CGLDestroyPixelFormat(pix);
    }

    // ---- loaded-image receipt -----------------------------------------------------------
    printf("SYMBOL avformat_open_input %s\n", image_of((void *)avformat_open_input));
    printf("SYMBOL avcodec_find_decoder %s\n", image_of((void *)avcodec_find_decoder));
    printf("SYMBOL av_version_info %s\n", image_of((void *)av_version_info));
    printf("SYMBOL mpv_create %s\n", image_of((void *)mpv_create));
    uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) printf("IMAGE %u %s\n", i, _dyld_get_image_name(i));

    if (mpv) mpv_terminate_destroy(mpv);
    printf("SUMMARY arch=%s translated=%d required_failures=%d\n", arch, translated, g_failures);
    return g_failures ? 1 : 0;
}
