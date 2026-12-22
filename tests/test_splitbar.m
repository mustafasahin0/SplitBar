#include "../src/SBEngine.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int g_pass = 0;
static int g_fail = 0;

#define CHECK(cond, msg) do { \
    if (cond) { g_pass++; } \
    else { fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); g_fail++; } \
} while (0)

#define NEAR(a, b, eps) (fabs((a) - (b)) <= (eps))

static void test_coordinates(void) {
    // Primary 1440x900 with 25pt menu bar and 50pt dock -> visible Cocoa rect (0, 50, 1440, 825)
    SBRect cocoa = { 0.0, 50.0, 1440.0, 825.0 };
    SBRect ax = sb_cocoa_to_ax_rect(cocoa, 900.0);
    CHECK(NEAR(ax.x, 0.0, 0.01) && NEAR(ax.y, 25.0, 0.01) &&
          NEAR(ax.w, 1440.0, 0.01) && NEAR(ax.h, 825.0, 0.01),
          "primary display Cocoa -> AX conversion");

    SBRect roundtrip = sb_ax_to_cocoa_rect(ax, 900.0);
    CHECK(NEAR(roundtrip.x, cocoa.x, 0.01) && NEAR(roundtrip.y, cocoa.y, 0.01) &&
          NEAR(roundtrip.w, cocoa.w, 0.01) && NEAR(roundtrip.h, cocoa.h, 0.01),
          "AX -> Cocoa roundtrip matches exactly");

    // External monitor stacked above primary (Cocoa y = 900..1980, height 1080)
    SBRect upperCocoa = { -240.0, 900.0, 1920.0, 1080.0 };
    SBRect upperAX = sb_cocoa_to_ax_rect(upperCocoa, 900.0);
    CHECK(NEAR(upperAX.x, -240.0, 0.01) && NEAR(upperAX.y, -1080.0, 0.01),
          "upper secondary monitor converts to negative AX Y");

    // Intersection area
    SBRect a = { 0, 0, 100, 100 };
    SBRect b = { 50, 25, 100, 100 };
    CHECK(NEAR(sb_rect_intersection_area(a, b), 50.0 * 75.0, 0.01), "overlapping intersection area");
    SBRect c = { 200, 200, 50, 50 };
    CHECK(NEAR(sb_rect_intersection_area(a, c), 0.0, 0.01), "disjoint intersection area is 0");
}

static void test_all_layouts_exact_tiling(void) {
    SBRect screen = { 0.0, 25.0, 1440.0, 875.0 };

    for (int t = 0; t < SBLayoutCount; t++) {
        SBLayoutType lt = (SBLayoutType)t;
        SBLayoutConfig cfg = sb_layout_default_config(lt, 8, 4);
        SBRect panes[kSBMaxPanes];
        SBDividerSpec divs[kSBMaxDividers];
        int divCount = 0;
        int n = sb_layout_compute(&cfg, screen, NULL, panes, divs, &divCount);

        CHECK(n == sb_layout_pane_count(lt), "pane count matches layout type");
        CHECK(divCount >= 1 && divCount <= kSBMaxDividers, "valid divider count");

        // Verify all panes stay strictly inside inset work area and do not overlap each other
        SBRect work = { 4.0, 29.0, 1432.0, 867.0 };
        for (int i = 0; i < n; i++) {
            CHECK(panes[i].x >= work.x - 0.01 &&
                  panes[i].y >= work.y - 0.01 &&
                  panes[i].x + panes[i].w <= work.x + work.w + 0.01 &&
                  panes[i].y + panes[i].h <= work.y + work.h + 0.01,
                  "pane stays strictly inside padded work bounds");
            CHECK(panes[i].w >= 100.0 && panes[i].h >= 100.0, "pane has positive usable dimensions");

            for (int j = i + 1; j < n; j++) {
                CHECK(NEAR(sb_rect_intersection_area(panes[i], panes[j]), 0.0, 0.01),
                      "panes never overlap");
            }
        }

        // Verify divider hit rects always meet minimum grab thickness even at gap = 0
        cfg.innerGap = 0;
        int divCountZero = 0;
        sb_layout_compute(&cfg, screen, NULL, panes, divs, &divCountZero);
        for (int d = 0; d < divCountZero; d++) {
            if (divs[d].axis == SBDividerVertical) {
                CHECK(divs[d].hitRect.w >= kSBMinHitThickness, "vertical hit rect >= 12pt at gap=0");
            } else if (divs[d].axis == SBDividerHorizontal) {
                CHECK(divs[d].hitRect.h >= kSBMinHitThickness, "horizontal hit rect >= 12pt at gap=0");
            } else {
                CHECK(divs[d].hitRect.w >= kSBCrossHandleSize && divs[d].hitRect.h >= kSBCrossHandleSize,
                      "cross hit rect >= 22x22pt");
            }
        }
    }
}

static void test_2col_exact_gap_and_drag(void) {
    SBRect screen = { 0.0, 0.0, 1008.0, 800.0 };
    SBLayoutConfig cfg = sb_layout_default_config(SBLayout2Cols, 8, 0);
    SBRect panes[kSBMaxPanes];
    SBDividerSpec divs[kSBMaxDividers];
    int divCount = 0;

    int n = sb_layout_compute(&cfg, screen, NULL, panes, divs, &divCount);
    CHECK(n == 2 && divCount == 1, "2Cols returns 2 panes and 1 divider");
    CHECK(NEAR(panes[0].w, 500.0, 0.01) && NEAR(panes[1].w, 500.0, 0.01), "exact 500 + 8 + 500 = 1008");
    CHECK(NEAR(panes[1].x - (panes[0].x + panes[0].w), 8.0, 0.01), "exact 8pt inner gap");
    CHECK(divs[0].pctA == 50 && divs[0].pctB == 50, "divider badges report 50/50");

    // Drag to 65%
    bool snapped = false;
    bool changed = sb_layout_drag_divider(&cfg, 0, screen, 654.0, 400.0, false, true, true, NULL, &snapped);
    CHECK(changed && !snapped, "Shift disables magnetic snap on drag");
    CHECK(NEAR(cfg.ratios[0], 0.65, 0.005), "drag ratio updates to ~65%");

    // Drag near 50% with magnetic snap ON
    sb_layout_drag_divider(&cfg, 0, screen, 512.0, 400.0, false, false, true, NULL, &snapped);
    CHECK(snapped && NEAR(cfg.ratios[0], 0.50, 0.001), "magnetic snap engages near 50%");

    // Clamp against custom app minimum width (e.g. Spotify minW = 420 on pane 0)
    SBSize minSizes[kSBMaxPanes] = { {420.0, 200.0}, {300.0, 200.0}, {180.0, 180.0}, {180.0, 180.0} };
    sb_layout_drag_divider(&cfg, 0, screen, 100.0, 400.0, false, true, false, minSizes, &snapped);
    sb_layout_compute(&cfg, screen, minSizes, panes, divs, &divCount);
    CHECK(panes[0].w >= 419.0, "drag respects per-window minimum width");
}

static void test_4grid_cross_and_alt_unlink(void) {
    SBRect screen = { 0.0, 0.0, 1200.0, 800.0 };
    SBLayoutConfig cfg = sb_layout_default_config(SBLayout4Grid, 8, 0);
    SBRect panes[kSBMaxPanes];
    SBDividerSpec divs[kSBMaxDividers];
    int divCount = 0;

    int n = sb_layout_compute(&cfg, screen, NULL, panes, divs, &divCount);
    CHECK(n == 4 && divCount == 3, "linked 4Grid has 3 dividers (V, H, Cross)");
    CHECK(divs[2].axis == SBDividerCross, "divider 2 is center 2D cross handle");

    // Drag Cross handle (div 2) to ~60% X, ~40% Y
    bool snapped = false;
    bool changed = sb_layout_drag_divider(&cfg, 2, screen, 720.0, 320.0, false, true, false, NULL, &snapped);
    CHECK(changed && cfg.gridLinked, "cross drag updates both axes while staying linked");
    CHECK(NEAR(cfg.ratios[0], 0.60, 0.01) && NEAR(cfg.ratios[1], 0.40, 0.01) && NEAR(cfg.ratios[2], 0.40, 0.01),
          "cross drag sets X=60% and Y=40%");

    // Option-drag left side of horizontal divider (div 1) -> unlinks left/right row heights!
    sb_layout_drag_divider(&cfg, 1, screen, 200.0, 560.0, true, true, false, NULL, &snapped);
    CHECK(!cfg.gridLinked, "Option-drag unlinks 2x2 grid rows");
    CHECK(NEAR(cfg.ratios[1], 0.70, 0.015) && NEAR(cfg.ratios[2], 0.40, 0.015),
          "left row moves to 70% while right row stays at 40%");

    // Compute unlinked grid -> should produce V + Left H + Right H
    sb_layout_compute(&cfg, screen, NULL, panes, divs, &divCount);
    CHECK(divCount == 3 && divs[1].isLeftHalf && divs[2].isRightHalf,
          "unlinked 2x2 grid produces separate left and right horizontal dividers");

    // Drag left horizontal back close to right (40%) with snap ON -> auto re-links!
    sb_layout_drag_divider(&cfg, 1, screen, 200.0, 324.0, false, false, true, NULL, &snapped);
    CHECK(cfg.gridLinked && NEAR(cfg.ratios[1], cfg.ratios[2], 0.001),
          "dragging unlinked row back into alignment re-links 2x2 grid");
}

static void test_nudge_equalize_summary(void) {
    SBRect screen = { 0.0, 0.0, 1440.0, 900.0 };
    SBLayoutConfig cfg = sb_layout_default_config(SBLayout3MainLeft, 8, 4);

    CHECK(sb_layout_nudge(&cfg, 1, 0, 0.05, screen, NULL), "nudge right succeeds");
    CHECK(NEAR(cfg.ratios[0], 0.55, 0.001), "ratio[0] increased to 0.55");
    CHECK(sb_layout_nudge(&cfg, 0, -1, 0.10, screen, NULL), "nudge up succeeds");
    CHECK(NEAR(cfg.ratios[1], 0.40, 0.001), "ratio[1] decreased to 0.40");

    char summary[48];
    sb_layout_format_summary(&cfg, summary, sizeof(summary));
    CHECK(strstr(summary, "55/45") != NULL && strstr(summary, "40/60") != NULL,
          "layout summary reflects current ratios");

    sb_layout_equalize(&cfg);
    CHECK(NEAR(cfg.ratios[0], 0.50, 0.001) && NEAR(cfg.ratios[1], 0.50, 0.001),
          "equalize restores 50/50");

    // 3Cols quick presets & equalize
    SBLayoutConfig c3 = sb_layout_default_config(SBLayout3Cols, 8, 0);
    CHECK(NEAR(c3.ratios[0], 1.0 / 3.0, 0.001) && NEAR(c3.ratios[1], 2.0 / 3.0, 0.001),
          "3Cols defaults to 33/33/33");
    SBQuickPreset qp[4];
    CHECK(sb_layout_quick_presets(SBLayout3Cols, qp) == 4, "3Cols exposes 4 quick presets");
}

static void test_presets_and_persistence(void) {
    SBCustomPresetStore store;
    sb_presets_init(&store);

    SBLayoutConfig c1 = sb_layout_default_config(SBLayout2Cols, 8, 4);
    c1.ratios[0] = 0.65;
    CHECK(sb_presets_add(&store, "Code + Docs", &c1), "add custom preset 1");

    SBLayoutConfig c2 = sb_layout_default_config(SBLayout3MainLeft, 4, 0);
    c2.ratios[0] = 0.62; c2.ratios[1] = 0.45;
    CHECK(sb_presets_add(&store, NULL, &c2), "add custom preset with auto-generated name");
    CHECK(store.count == 2 && store.items[1].name[0] != '\0', "auto name populated");

    char tmpFile[128];
    snprintf(tmpFile, sizeof(tmpFile), "/tmp/sb_test_presets_%d.bin", (int)getpid());
    CHECK(sb_presets_save_file(&store, tmpFile), "save presets binary file");

    SBCustomPresetStore loaded;
    sb_presets_init(&loaded);
    CHECK(sb_presets_load_file(&loaded, tmpFile), "reload presets binary file");
    unlink(tmpFile);

    CHECK(loaded.count == 2, "reloaded count matches");
    CHECK(strcmp(loaded.items[0].name, "Code + Docs") == 0, "reloaded preset name matches");
    CHECK(NEAR(loaded.items[0].config.ratios[0], 0.65, 0.0001), "reloaded ratio matches");
    CHECK(loaded.items[1].config.type == SBLayout3MainLeft && loaded.items[1].config.innerGap == 4,
          "reloaded layout & gap match");

    CHECK(sb_presets_delete(&loaded, loaded.items[0].id), "delete first preset");
    CHECK(loaded.count == 1 && loaded.items[0].config.type == SBLayout3MainLeft, "remaining preset shifts cleanly");

    // Fill beyond capacity -> evicts oldest cleanly
    for (int i = 0; i < kSBMaxCustomPresets + 3; i++) {
        sb_presets_add(&loaded, "Fill", &c1);
    }
    CHECK(loaded.count == kSBMaxCustomPresets, "preset store caps at kSBMaxCustomPresets");
}

static void test_undo_stack(void) {
    SBUndoStack st;
    sb_undo_init(&st);
    CHECK(!sb_undo_can_pop(&st), "fresh undo stack is empty");

    for (int i = 1; i <= kSBUndoCapacity + 2; i++) {
        SBUndoSnapshot s;
        memset(&s, 0, sizeof(s));
        s.displayId = (uint32_t)i;
        s.count = 2;
        s.entries[0].pid = 100 + i;
        s.entries[0].frame = (SBRect){ (double)i * 10.0, 20.0, 500.0, 400.0 };
        sb_undo_push(&st, &s);
    }
    CHECK(st.count == kSBUndoCapacity, "undo stack caps cleanly at ring capacity");

    SBUndoSnapshot popped;
    CHECK(sb_undo_pop(&st, &popped) && popped.displayId == (uint32_t)(kSBUndoCapacity + 2),
          "LIFO pop returns newest snapshot");
}

static void test_url_parser_and_updates(void) {
    SBURLCommand cmd;

    CHECK(sb_parse_url_command("splitbar://open", &cmd) && cmd.action == SBURLActionOpen,
          "parse splitbar://open");
    CHECK(sb_parse_url_command("splitbar://equalize", &cmd) && cmd.action == SBURLActionEqualize,
          "parse splitbar://equalize");
    CHECK(sb_parse_url_command("splitbar://swap", &cmd) && cmd.action == SBURLActionSwap,
          "parse splitbar://swap");
    CHECK(sb_parse_url_command("splitbar://undo", &cmd) && cmd.action == SBURLActionUndo,
          "parse splitbar://undo");
    CHECK(sb_parse_url_command("splitbar://release", &cmd) && cmd.action == SBURLActionRelease,
          "parse splitbar://release");

    CHECK(sb_parse_url_command("splitbar://split/2cols?ratios=65,35", &cmd) &&
          cmd.action == SBURLActionSplit &&
          cmd.layoutType == SBLayout2Cols &&
          cmd.hasCustomRatios && cmd.ratioCount == 1 &&
          NEAR(cmd.ratios[0], 0.65, 0.001),
          "parse splitbar://split/2cols?ratios=65,35");

    CHECK(sb_parse_url_command("splitbar://split/3cols?ratios=50,25,25", &cmd) &&
          cmd.action == SBURLActionSplit &&
          cmd.layoutType == SBLayout3Cols &&
          cmd.hasCustomRatios && cmd.ratioCount == 2 &&
          NEAR(cmd.ratios[0], 0.50, 0.001) && NEAR(cmd.ratios[1], 0.75, 0.001),
          "parse splitbar://split/3cols?ratios=50,25,25");

    CHECK(sb_parse_url_command("splitbar://split/grid", &cmd) &&
          cmd.action == SBURLActionSplit && cmd.layoutType == SBLayout4Grid,
          "parse splitbar://split/grid");

    CHECK(!sb_parse_url_command("https://example.com", &cmd), "reject non-splitbar scheme");
    CHECK(!sb_parse_url_command("splitbar://split/invalid", &cmd), "reject unknown layout slug");
    CHECK(!sb_parse_url_command("splitbar://unknown", &cmd), "reject unknown command");

    // Semver & GitHub release tag extraction
    CHECK(sb_is_version_newer("v1.0.1", "v1.0.0"), "1.0.1 > 1.0.0");
    CHECK(sb_is_version_newer("1.2.0", "1.1.9"), "1.2.0 > 1.1.9");
    CHECK(!sb_is_version_newer("1.0.0", "1.0.0"), "1.0.0 not newer than 1.0.0");
    CHECK(!sb_is_version_newer("0.9.9", "1.0.0"), "0.9.9 not newer than 1.0.0");

    char tag[16] = {0};
    const char *hdrs = "HTTP/2 302 \r\nlocation: https://github.com/mustafasahin0/SplitBar/releases/tag/v1.2.3\r\n";
    CHECK(sb_extract_github_release_tag(hdrs, tag) && strcmp(tag, "v1.2.3") == 0,
          "extract valid GitHub release tag");
    CHECK(!sb_extract_github_release_tag("location: https://evil.example/tag/v9.9.9\r\n", tag),
          "reject untrusted redirect host");

    char lockPath[320] = {0};
    sb_build_lock_path(lockPath, sizeof(lockPath));
    CHECK(strstr(lockPath, "splitbar") != NULL && strstr(lockPath, ".lock") != NULL,
          "lock path constructed cleanly");
}

int main(void) {
    test_coordinates();
    test_all_layouts_exact_tiling();
    test_2col_exact_gap_and_drag();
    test_4grid_cross_and_alt_unlink();
    test_nudge_equalize_summary();
    test_presets_and_persistence();
    test_undo_stack();
    test_url_parser_and_updates();

    printf("SplitBar unit tests: %d passed, %d failed\n", g_pass, g_fail);
    return (g_fail == 0) ? 0 : 1;
}
