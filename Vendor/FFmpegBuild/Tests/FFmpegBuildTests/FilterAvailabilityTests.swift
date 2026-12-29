import Testing
import AetherLibavfilter
import AetherLibavutil

/// Proves the zscale + tonemap filters (and the graph endpoints) are
/// actually compiled into the shipped libavfilter. `avfilter_get_by_name`
/// returns non-nil only when the filter was enabled at configure time. If a
/// future build drops `--enable-filter=zscale`, the HDR tone-map path that
/// depends on this silently breaks; this test catches it.
struct FilterAvailabilityTests {

    @Test("zscale filter is available")
    func zscaleAvailable() {
        #expect(avfilter_get_by_name("zscale") != nil)
    }

    @Test("tonemap filter is available")
    func tonemapAvailable() {
        #expect(avfilter_get_by_name("tonemap") != nil)
    }

    @Test("graph endpoint + support filters are available")
    func endpointsAvailable() {
        #expect(avfilter_get_by_name("buffer") != nil)
        #expect(avfilter_get_by_name("buffersink") != nil)
        #expect(avfilter_get_by_name("format") != nil)
        #expect(avfilter_get_by_name("colorspace") != nil)
    }

    @Test("deinterlacers are available")
    func deinterlacersAvailable() {
        // AetherEngine's software-decode path deinterlaces interlaced
        // MPEG-2 / VC-1 / MPEG-4 through bwdif (yadif fallback); if a
        // future build drops them the engine silently renders combing.
        #expect(avfilter_get_by_name("bwdif") != nil)
        #expect(avfilter_get_by_name("yadif") != nil)
    }

    @Test("GPU deinterlacers are available")
    func gpuDeinterlacersAvailable() {
        // AetherEngine deinterlaces VideoToolbox frames with bwdif_videotoolbox
        // (patches/bwdif-videotoolbox.patch) and falls back to yadif_videotoolbox;
        // hwupload gets the frames there.
        for name in ["bwdif_videotoolbox", "yadif_videotoolbox", "hwupload"] {
            #expect(avfilter_get_by_name(name) != nil, "\(name) missing")
        }
    }

    @Test("bwdecomb_videotoolbox is available")
    func bwdecombAvailable() {
        // AetherEngine's opt-in decomb (patches/bwdecomb-videotoolbox.patch, AetherEngine#1230)
        // takes bwdif_videotoolbox's place in the GPU graph. Without it the engine falls back to
        // bwdif_videotoolbox, so a missing filter would only show as "no change" on a device.
        #expect(avfilter_get_by_name("bwdecomb_videotoolbox") != nil)
    }

    @Test("the GPU deinterlacers have strict_still")
    func strictStillAvailable() throws {
        // patches/bwdif-videotoolbox-strict-still.patch, AetherEngine#1413. An unknown option in
        // the graph description fails the graph, and the engine would fall back to another filter.
        for name in ["bwdif_videotoolbox", "bwdecomb_videotoolbox"] {
            let filter = try #require(avfilter_get_by_name(name))
            var filterClass = filter.pointee.priv_class
            let option = withUnsafeMutablePointer(to: &filterClass) {
                av_opt_find($0, "strict_still", nil, 0, AV_OPT_SEARCH_FAKE_OBJ)
            }
            #expect(option != nil, "\(name) has no strict_still")
        }
    }

    @Test("inverse telecine filters are available")
    func inverseTelecineAvailable() {
        // AetherEngine#853 detects telecine with idet and undoes it with
        // fieldmatch + decimate; without them 3:2 film stays at 29.97.
        for name in ["idet", "fieldmatch", "decimate"] {
            #expect(avfilter_get_by_name(name) != nil, "\(name) missing")
        }
    }

    @Test("GPU inverse telecine filters are available")
    func gpuInverseTelecineAvailable() {
        // fieldmatch_videotoolbox and decimate_videotoolbox
        // (patches/ivtc-videotoolbox.patch, AetherEngine#1108) run the inverse
        // telecine of AetherEngine#853 on VideoToolbox frames.
        for name in ["fieldmatch_videotoolbox", "decimate_videotoolbox"] {
            #expect(avfilter_get_by_name(name) != nil, "\(name) missing")
        }
    }

    @Test("audio shaping filters are available")
    func audioShapingAvailable() {
        // AetherEngine#923 builds one graph after its resampler: the stereo
        // dialogue lift, night mode and the lookahead limiter. Without any one
        // of them the graph fails to configure and the engine plays the audio
        // without its dynamics.
        for name in ["abuffer", "abuffersink", "aformat", "aresample", "pan",
                     "dialoguenhance", "acompressor", "alimiter"] {
            #expect(avfilter_get_by_name(name) != nil, "\(name) missing")
        }
    }
}
