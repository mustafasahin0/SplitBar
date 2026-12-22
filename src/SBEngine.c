#include "SBEngine.h"

#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#define SB_PRESET_MAGIC   0x53504C42u  // 'SPLB'
#define SB_PRESET_VERSION 1u

static inline double sb_clamp_d(double v, double lo, double hi) {
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
}

static inline double sb_max_d(double a, double b) { return a > b ? a : b; }
static inline double sb_min_d(double a, double b) { return a < b ? a : b; }

static double sb_min_w(const SBSize *minSizes, int pane) {
    if (minSizes && pane >= 0 && pane < kSBMaxPanes && minSizes[pane].w > 40.0) {
        return minSizes[pane].w;
    }
    return kSBMinPaneDefault;
}

static double sb_min_h(const SBSize *minSizes, int pane) {
    if (minSizes && pane >= 0 && pane < kSBMaxPanes && minSizes[pane].h > 40.0) {
        return minSizes[pane].h;
    }
    return kSBMinPaneDefault;
}

static double sb_apply_magnetic_snap(double v, bool enabled, bool *outSnapped) {
    if (outSnapped) *outSnapped = false;
    if (!enabled) return v;
    static const double kSnaps[] = { 0.25, 1.0 / 3.0, 0.50, 2.0 / 3.0, 0.75 };
    for (size_t i = 0; i < sizeof(kSnaps) / sizeof(kSnaps[0]); i++) {
        if (fabs(v - kSnaps[i]) <= kSBMagneticThreshold) {
            if (outSnapped) *outSnapped = true;
            return kSnaps[i];
        }
    }
    return v;
}

static SBRect sb_work_rect(SBRect container, int outerPadding) {
    int pad = sb_clamp_padding(outerPadding);
    double maxPad = sb_min_d(container.w, container.h) * 0.20;
    double p = sb_min_d((double)pad, maxPad);
    SBRect r;
    r.x = round(container.x + p);
    r.y = round(container.y + p);
    r.w = round(sb_max_d(0.0, container.w - 2.0 * p));
    r.h = round(sb_max_d(0.0, container.h - 2.0 * p));
    return r;
}

// Compute K (2..4) exact integer 1D spans inside [start, start + total] with gap.
// boundaries[0..K-2] are normalized split fractions in (0, 1).
// minSpans[0..K-1] are desired pixel minimums per segment.
static void sb_split_1d(double start,
                        double total,
                        int gap,
                        int k,
                        const double *boundaries,
                        const double *minSpans,
                        double *outPos,
                        double *outSize,
                        double *outActualBoundaries) {
    double g = (double)sb_clamp_gap(gap);
    if (total <= (double)(k - 1) * g + (double)k * 20.0) {
        g = 0.0;
    }
    double avail = sb_max_d((double)k, total - (double)(k - 1) * g);

    // Scale minimum fractions down proportionally if the screen is smaller than sum of minimums
    double minFrac[4] = { 0.10, 0.10, 0.10, 0.10 };
    double sumMin = 0.0;
    for (int i = 0; i < k; i++) {
        double m = (minSpans && minSpans[i] > 1.0) ? minSpans[i] : kSBMinPaneDefault;
        minFrac[i] = m / avail;
        if (minFrac[i] < 0.08) minFrac[i] = 0.08;
        sumMin += minFrac[i];
    }
    if (sumMin > 0.92) {
        double scale = 0.92 / sumMin;
        for (int i = 0; i < k; i++) minFrac[i] *= scale;
    }

    // Clamp boundaries monotonically respecting per-segment minFrac
    double b[5];
    b[0] = 0.0;
    b[k] = 1.0;
    for (int i = 1; i < k; i++) {
        double lo = b[i - 1] + minFrac[i - 1];
        double remMin = 0.0;
        for (int j = i; j < k; j++) remMin += minFrac[j];
        double hi = 1.0 - remMin;
        if (hi < lo) hi = lo;
        b[i] = sb_clamp_d(boundaries[i - 1], lo, hi);
        if (outActualBoundaries) outActualBoundaries[i - 1] = b[i];
    }

    double cur = round(start);
    double endTotal = round(start + total);
    for (int i = 0; i < k; i++) {
        outPos[i] = cur;
        double segEnd;
        if (i == k - 1) {
            segEnd = endTotal;
        } else {
            segEnd = round(start + b[i + 1] * avail + (double)i * g);
            if (segEnd < cur + 1.0) segEnd = cur + 1.0;
        }
        outSize[i] = sb_max_d(1.0, segEnd - cur);
        cur = segEnd + g;
    }
}

static SBDividerSpec sb_make_vdiv(double gutterX,
                                  double gutterW,
                                  double y,
                                  double h,
                                  int ratioIdx,
                                  int paneA,
                                  int paneB,
                                  double pctAFloat,
                                  double pctBFloat) {
    SBDividerSpec d;
    memset(&d, 0, sizeof(d));
    d.axis = SBDividerVertical;
    d.visualRect = (SBRect){ gutterX, y, gutterW, h };
    double hitW = sb_max_d(gutterW, kSBMinHitThickness);
    double cx = gutterX + gutterW * 0.5;
    d.hitRect = (SBRect){ round(cx - hitW * 0.5), y, hitW, h };
    d.ratioIndex = ratioIdx;
    d.ratioIndexY = -1;
    d.paneA = paneA;
    d.paneB = paneB;
    d.pctA = (int)llround(pctAFloat * 100.0);
    d.pctB = (int)llround(pctBFloat * 100.0);
    return d;
}

static SBDividerSpec sb_make_hdiv(double x,
                                  double w,
                                  double gutterY,
                                  double gutterH,
                                  int ratioIdx,
                                  int paneA,
                                  int paneB,
                                  double pctAFloat,
                                  double pctBFloat) {
    SBDividerSpec d;
    memset(&d, 0, sizeof(d));
    d.axis = SBDividerHorizontal;
    d.visualRect = (SBRect){ x, gutterY, w, gutterH };
    double hitH = sb_max_d(gutterH, kSBMinHitThickness);
    double cy = gutterY + gutterH * 0.5;
    d.hitRect = (SBRect){ x, round(cy - hitH * 0.5), w, hitH };
    d.ratioIndex = ratioIdx;
    d.ratioIndexY = -1;
    d.paneA = paneA;
    d.paneB = paneB;
    d.pctA = (int)llround(pctAFloat * 100.0);
    d.pctB = (int)llround(pctBFloat * 100.0);
    return d;
}

// -----------------------------------------------------------------------------
// Coordinate Transforms
// -----------------------------------------------------------------------------

SBRect sb_cocoa_to_ax_rect(SBRect cocoaRect, double primaryDisplayHeight) {
    SBRect ax;
    ax.x = cocoaRect.x;
    ax.y = primaryDisplayHeight - (cocoaRect.y + cocoaRect.h);
    ax.w = cocoaRect.w;
    ax.h = cocoaRect.h;
    return ax;
}

SBRect sb_ax_to_cocoa_rect(SBRect axRect, double primaryDisplayHeight) {
    SBRect c;
    c.x = axRect.x;
    c.y = primaryDisplayHeight - (axRect.y + axRect.h);
    c.w = axRect.w;
    c.h = axRect.h;
    return c;
}

double sb_rect_intersection_area(SBRect a, SBRect b) {
    double x1 = sb_max_d(a.x, b.x);
    double y1 = sb_max_d(a.y, b.y);
    double x2 = sb_min_d(a.x + a.w, b.x + b.w);
    double y2 = sb_min_d(a.y + a.h, b.y + b.h);
    if (x2 <= x1 || y2 <= y1) return 0.0;
    return (x2 - x1) * (y2 - y1);
}

// -----------------------------------------------------------------------------
// Layout Metadata, Defaults & Presets
// -----------------------------------------------------------------------------

int sb_layout_pane_count(SBLayoutType type) {
    switch (type) {
        case SBLayout2Cols:
        case SBLayout2Rows:
            return 2;
        case SBLayout3Cols:
        case SBLayout3MainLeft:
        case SBLayout3MainRight:
        case SBLayout3MainTop:
            return 3;
        case SBLayout4Grid:
        case SBLayout4MainLeft:
        case SBLayout4Cols:
            return 4;
        default:
            return 2;
    }
}

const char *sb_layout_name(SBLayoutType type) {
    switch (type) {
        case SBLayout2Cols:      return "2 Columns";
        case SBLayout2Rows:      return "2 Rows";
        case SBLayout3Cols:      return "3 Columns";
        case SBLayout3MainLeft:  return "Main Left + 2";
        case SBLayout3MainRight: return "2 + Main Right";
        case SBLayout3MainTop:   return "Top + 2 Bottom";
        case SBLayout4Grid:      return "2\xC3\x97" "2 Grid";
        case SBLayout4MainLeft:  return "Main Left + 3";
        case SBLayout4Cols:      return "4 Columns";
        default:                 return "2 Columns";
    }
}

const char *sb_layout_short_name(SBLayoutType type) {
    switch (type) {
        case SBLayout2Cols:      return "Columns";
        case SBLayout2Rows:      return "Rows";
        case SBLayout3Cols:      return "3 Cols";
        case SBLayout3MainLeft:  return "Main L";
        case SBLayout3MainRight: return "Main R";
        case SBLayout3MainTop:   return "Main T";
        case SBLayout4Grid:      return "2\xC3\x97" "2 Grid";
        case SBLayout4MainLeft:  return "Main L";
        case SBLayout4Cols:      return "4 Cols";
        default:                 return "Columns";
    }
}

SBLayoutType sb_layout_default_for_pane_count(int paneCount) {
    if (paneCount <= 2) return SBLayout2Cols;
    if (paneCount == 3) return SBLayout3MainLeft;
    return SBLayout4Grid;
}

int sb_layouts_for_pane_count(int paneCount, SBLayoutType outTypes[4]) {
    if (!outTypes) return 0;
    if (paneCount <= 2) {
        outTypes[0] = SBLayout2Cols;
        outTypes[1] = SBLayout2Rows;
        return 2;
    }
    if (paneCount == 3) {
        outTypes[0] = SBLayout3Cols;
        outTypes[1] = SBLayout3MainLeft;
        outTypes[2] = SBLayout3MainRight;
        outTypes[3] = SBLayout3MainTop;
        return 4;
    }
    outTypes[0] = SBLayout4Grid;
    outTypes[1] = SBLayout4MainLeft;
    outTypes[2] = SBLayout4Cols;
    return 3;
}

int sb_clamp_gap(int gap) {
    if (gap < 0) return 0;
    if (gap > 16) return 16;
    return gap;
}

int sb_clamp_padding(int padding) {
    if (padding < 0) return 0;
    if (padding > 16) return 16;
    return padding;
}

SBLayoutConfig sb_layout_default_config(SBLayoutType type, int innerGap, int outerPadding) {
    SBLayoutConfig cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.type = (type >= 0 && type < SBLayoutCount) ? type : SBLayout2Cols;
    cfg.innerGap = sb_clamp_gap(innerGap);
    cfg.outerPadding = sb_clamp_padding(outerPadding);
    cfg.gridLinked = true;
    sb_layout_equalize(&cfg);
    return cfg;
}

void sb_layout_equalize(SBLayoutConfig *cfg) {
    if (!cfg) return;
    switch (cfg->type) {
        case SBLayout2Cols:
        case SBLayout2Rows:
            cfg->ratios[0] = 0.50;
            cfg->ratios[1] = 0.50;
            cfg->ratios[2] = 0.50;
            break;
        case SBLayout3Cols:
            cfg->ratios[0] = 1.0 / 3.0;
            cfg->ratios[1] = 2.0 / 3.0;
            cfg->ratios[2] = 0.50;
            break;
        case SBLayout3MainLeft:
        case SBLayout3MainRight:
        case SBLayout3MainTop:
            cfg->ratios[0] = 0.50;
            cfg->ratios[1] = 0.50;
            cfg->ratios[2] = 0.50;
            break;
        case SBLayout4Grid:
            cfg->ratios[0] = 0.50;
            cfg->ratios[1] = 0.50;
            cfg->ratios[2] = 0.50;
            cfg->gridLinked = true;
            break;
        case SBLayout4MainLeft:
            cfg->ratios[0] = 0.50;
            cfg->ratios[1] = 1.0 / 3.0;
            cfg->ratios[2] = 2.0 / 3.0;
            break;
        case SBLayout4Cols:
            cfg->ratios[0] = 0.25;
            cfg->ratios[1] = 0.50;
            cfg->ratios[2] = 0.75;
            break;
        default:
            cfg->ratios[0] = 0.50;
            cfg->ratios[1] = 0.50;
            cfg->ratios[2] = 0.50;
            break;
    }
}

int sb_layout_quick_presets(SBLayoutType type, SBQuickPreset outPresets[4]) {
    if (!outPresets) return 0;
    memset(outPresets, 0, sizeof(SBQuickPreset) * 4);
    switch (type) {
        case SBLayout2Cols:
        case SBLayout2Rows:
            strlcpy(outPresets[0].label, "50 / 50", sizeof(outPresets[0].label));
            outPresets[0].ratios[0] = 0.50;
            strlcpy(outPresets[1].label, "60 / 40", sizeof(outPresets[1].label));
            outPresets[1].ratios[0] = 0.60;
            strlcpy(outPresets[2].label, "70 / 30", sizeof(outPresets[2].label));
            outPresets[2].ratios[0] = 0.70;
            strlcpy(outPresets[3].label, "35 / 65", sizeof(outPresets[3].label));
            outPresets[3].ratios[0] = 0.35;
            return 4;
        case SBLayout3Cols:
            strlcpy(outPresets[0].label, "33/33/33", sizeof(outPresets[0].label));
            outPresets[0].ratios[0] = 1.0 / 3.0; outPresets[0].ratios[1] = 2.0 / 3.0;
            strlcpy(outPresets[1].label, "50/25/25", sizeof(outPresets[1].label));
            outPresets[1].ratios[0] = 0.50; outPresets[1].ratios[1] = 0.75;
            strlcpy(outPresets[2].label, "25/50/25", sizeof(outPresets[2].label));
            outPresets[2].ratios[0] = 0.25; outPresets[2].ratios[1] = 0.75;
            strlcpy(outPresets[3].label, "25/25/50", sizeof(outPresets[3].label));
            outPresets[3].ratios[0] = 0.25; outPresets[3].ratios[1] = 0.50;
            return 4;
        case SBLayout3MainLeft:
        case SBLayout3MainRight:
        case SBLayout3MainTop:
            strlcpy(outPresets[0].label, "50 / 50", sizeof(outPresets[0].label));
            outPresets[0].ratios[0] = 0.50; outPresets[0].ratios[1] = 0.50;
            strlcpy(outPresets[1].label, "60 / 40", sizeof(outPresets[1].label));
            outPresets[1].ratios[0] = 0.60; outPresets[1].ratios[1] = 0.50;
            strlcpy(outPresets[2].label, "65 / 35", sizeof(outPresets[2].label));
            outPresets[2].ratios[0] = 0.65; outPresets[2].ratios[1] = 0.50;
            strlcpy(outPresets[3].label, "60 / 65", sizeof(outPresets[3].label));
            outPresets[3].ratios[0] = 0.60; outPresets[3].ratios[1] = 0.65;
            return 4;
        case SBLayout4Grid:
            strlcpy(outPresets[0].label, "50\xC3\x97" "50", sizeof(outPresets[0].label));
            outPresets[0].ratios[0] = 0.50; outPresets[0].ratios[1] = 0.50; outPresets[0].ratios[2] = 0.50; outPresets[0].gridLinked = true;
            strlcpy(outPresets[1].label, "60\xC3\x97" "50", sizeof(outPresets[1].label));
            outPresets[1].ratios[0] = 0.60; outPresets[1].ratios[1] = 0.50; outPresets[1].ratios[2] = 0.50; outPresets[1].gridLinked = true;
            strlcpy(outPresets[2].label, "65\xC3\x97" "55", sizeof(outPresets[2].label));
            outPresets[2].ratios[0] = 0.65; outPresets[2].ratios[1] = 0.55; outPresets[2].ratios[2] = 0.55; outPresets[2].gridLinked = true;
            strlcpy(outPresets[3].label, "50\xC3\x97" "65", sizeof(outPresets[3].label));
            outPresets[3].ratios[0] = 0.50; outPresets[3].ratios[1] = 0.65; outPresets[3].ratios[2] = 0.65; outPresets[3].gridLinked = true;
            return 4;
        case SBLayout4MainLeft:
            strlcpy(outPresets[0].label, "50 / Eq", sizeof(outPresets[0].label));
            outPresets[0].ratios[0] = 0.50; outPresets[0].ratios[1] = 1.0 / 3.0; outPresets[0].ratios[2] = 2.0 / 3.0;
            strlcpy(outPresets[1].label, "60 / Eq", sizeof(outPresets[1].label));
            outPresets[1].ratios[0] = 0.60; outPresets[1].ratios[1] = 1.0 / 3.0; outPresets[1].ratios[2] = 2.0 / 3.0;
            strlcpy(outPresets[2].label, "65 / Eq", sizeof(outPresets[2].label));
            outPresets[2].ratios[0] = 0.65; outPresets[2].ratios[1] = 1.0 / 3.0; outPresets[2].ratios[2] = 2.0 / 3.0;
            return 3;
        case SBLayout4Cols:
            strlcpy(outPresets[0].label, "25 each", sizeof(outPresets[0].label));
            outPresets[0].ratios[0] = 0.25; outPresets[0].ratios[1] = 0.50; outPresets[0].ratios[2] = 0.75;
            strlcpy(outPresets[1].label, "40/20/20/20", sizeof(outPresets[1].label));
            outPresets[1].ratios[0] = 0.40; outPresets[1].ratios[1] = 0.60; outPresets[1].ratios[2] = 0.80;
            strlcpy(outPresets[2].label, "20/30/30/20", sizeof(outPresets[2].label));
            outPresets[2].ratios[0] = 0.20; outPresets[2].ratios[1] = 0.50; outPresets[2].ratios[2] = 0.80;
            return 3;
        default:
            return 0;
    }
}

void sb_layout_format_summary(const SBLayoutConfig *cfg, char *out, size_t cap) {
    if (!out || cap == 0) return;
    out[0] = '\0';
    if (!cfg) return;
    int r0 = (int)llround(cfg->ratios[0] * 100.0);
    int r1 = (int)llround(cfg->ratios[1] * 100.0);
    int r2 = (int)llround(cfg->ratios[2] * 100.0);
    switch (cfg->type) {
        case SBLayout2Cols:
        case SBLayout2Rows:
            snprintf(out, cap, "%d%% / %d%%", r0, 100 - r0);
            break;
        case SBLayout3Cols:
            snprintf(out, cap, "%d%% / %d%% / %d%%", r0, r1 - r0, 100 - r1);
            break;
        case SBLayout3MainLeft:
        case SBLayout3MainRight:
        case SBLayout3MainTop:
            snprintf(out, cap, "%d/%d \xC2\xB7 %d/%d", r0, 100 - r0, r1, 100 - r1);
            break;
        case SBLayout4Grid:
            if (cfg->gridLinked) {
                snprintf(out, cap, "%d/%d \xC3\x97 %d/%d", r0, 100 - r0, r1, 100 - r1);
            } else {
                snprintf(out, cap, "%d/%d \xC2\xB7 L%d R%d", r0, 100 - r0, r1, r2);
            }
            break;
        case SBLayout4MainLeft:
            snprintf(out, cap, "%d%% + %d/%d/%d", r0, r1, r2 - r1, 100 - r2);
            break;
        case SBLayout4Cols:
            snprintf(out, cap, "%d/%d/%d/%d", r0, r1 - r0, r2 - r1, 100 - r2);
            break;
        default:
            snprintf(out, cap, "%d%% / %d%%", r0, 100 - r0);
            break;
    }
}

// -----------------------------------------------------------------------------
// Layout Geometry Computation
// -----------------------------------------------------------------------------

int sb_layout_compute(const SBLayoutConfig *cfg,
                      SBRect container,
                      const SBSize *minSizes,
                      SBRect outPanes[kSBMaxPanes],
                      SBDividerSpec outDividers[kSBMaxDividers],
                      int *outDividerCount) {
    if (outDividerCount) *outDividerCount = 0;
    if (!cfg || !outPanes || container.w < 12.0 || container.h < 12.0) return 0;

    SBRect work = sb_work_rect(container, cfg->outerPadding);
    int gap = sb_clamp_gap(cfg->innerGap);
    int divCount = 0;
    double px[4], pw[4], py[4], ph[4], ab[3], ab2[3];

    switch (cfg->type) {
        case SBLayout2Cols: {
            double mins[2] = { sb_min_w(minSizes, 0), sb_min_w(minSizes, 1) };
            sb_split_1d(work.x, work.w, gap, 2, &cfg->ratios[0], mins, px, pw, ab);
            outPanes[0] = (SBRect){ px[0], work.y, pw[0], work.h };
            outPanes[1] = (SBRect){ px[1], work.y, pw[1], work.h };
            if (outDividers) {
                double gx = px[0] + pw[0];
                double gw = px[1] - gx;
                outDividers[divCount++] = sb_make_vdiv(gx, gw, work.y, work.h, 0, 0, 1, ab[0], 1.0 - ab[0]);
            }
            if (outDividerCount) *outDividerCount = divCount;
            return 2;
        }

        case SBLayout2Rows: {
            double mins[2] = { sb_min_h(minSizes, 0), sb_min_h(minSizes, 1) };
            sb_split_1d(work.y, work.h, gap, 2, &cfg->ratios[0], mins, py, ph, ab);
            outPanes[0] = (SBRect){ work.x, py[0], work.w, ph[0] };
            outPanes[1] = (SBRect){ work.x, py[1], work.w, ph[1] };
            if (outDividers) {
                double gy = py[0] + ph[0];
                double gh = py[1] - gy;
                outDividers[divCount++] = sb_make_hdiv(work.x, work.w, gy, gh, 0, 0, 1, ab[0], 1.0 - ab[0]);
            }
            if (outDividerCount) *outDividerCount = divCount;
            return 2;
        }

        case SBLayout3Cols: {
            double mins[3] = { sb_min_w(minSizes, 0), sb_min_w(minSizes, 1), sb_min_w(minSizes, 2) };
            sb_split_1d(work.x, work.w, gap, 3, &cfg->ratios[0], mins, px, pw, ab);
            outPanes[0] = (SBRect){ px[0], work.y, pw[0], work.h };
            outPanes[1] = (SBRect){ px[1], work.y, pw[1], work.h };
            outPanes[2] = (SBRect){ px[2], work.y, pw[2], work.h };
            if (outDividers) {
                double g0x = px[0] + pw[0];
                double g1x = px[1] + pw[1];
                outDividers[divCount++] = sb_make_vdiv(g0x, px[1] - g0x, work.y, work.h, 0, 0, 1, ab[0], ab[1] - ab[0]);
                outDividers[divCount++] = sb_make_vdiv(g1x, px[2] - g1x, work.y, work.h, 1, 1, 2, ab[1] - ab[0], 1.0 - ab[1]);
            }
            if (outDividerCount) *outDividerCount = divCount;
            return 3;
        }

        case SBLayout3MainLeft: {
            double minsX[2] = { sb_min_w(minSizes, 0), sb_max_d(sb_min_w(minSizes, 1), sb_min_w(minSizes, 2)) };
            double minsY[2] = { sb_min_h(minSizes, 1), sb_min_h(minSizes, 2) };
            sb_split_1d(work.x, work.w, gap, 2, &cfg->ratios[0], minsX, px, pw, ab);
            sb_split_1d(work.y, work.h, gap, 2, &cfg->ratios[1], minsY, py, ph, ab2);
            outPanes[0] = (SBRect){ px[0], work.y, pw[0], work.h };
            outPanes[1] = (SBRect){ px[1], py[0],  pw[1], ph[0] };
            outPanes[2] = (SBRect){ px[1], py[1],  pw[1], ph[1] };
            if (outDividers) {
                double gx = px[0] + pw[0];
                double gy = py[0] + ph[0];
                outDividers[divCount++] = sb_make_vdiv(gx, px[1] - gx, work.y, work.h, 0, 0, 1, ab[0], 1.0 - ab[0]);
                outDividers[divCount++] = sb_make_hdiv(px[1], pw[1], gy, py[1] - gy, 1, 1, 2, ab2[0], 1.0 - ab2[0]);
            }
            if (outDividerCount) *outDividerCount = divCount;
            return 3;
        }

        case SBLayout3MainRight: {
            double minsX[2] = { sb_max_d(sb_min_w(minSizes, 0), sb_min_w(minSizes, 1)), sb_min_w(minSizes, 2) };
            double minsY[2] = { sb_min_h(minSizes, 0), sb_min_h(minSizes, 1) };
            sb_split_1d(work.x, work.w, gap, 2, &cfg->ratios[0], minsX, px, pw, ab);
            sb_split_1d(work.y, work.h, gap, 2, &cfg->ratios[1], minsY, py, ph, ab2);
            outPanes[0] = (SBRect){ px[0], py[0],  pw[0], ph[0] };
            outPanes[1] = (SBRect){ px[0], py[1],  pw[0], ph[1] };
            outPanes[2] = (SBRect){ px[1], work.y, pw[1], work.h };
            if (outDividers) {
                double gx = px[0] + pw[0];
                double gy = py[0] + ph[0];
                outDividers[divCount++] = sb_make_vdiv(gx, px[1] - gx, work.y, work.h, 0, 0, 2, ab[0], 1.0 - ab[0]);
                outDividers[divCount++] = sb_make_hdiv(px[0], pw[0], gy, py[1] - gy, 1, 0, 1, ab2[0], 1.0 - ab2[0]);
            }
            if (outDividerCount) *outDividerCount = divCount;
            return 3;
        }

        case SBLayout3MainTop: {
            double minsY[2] = { sb_min_h(minSizes, 0), sb_max_d(sb_min_h(minSizes, 1), sb_min_h(minSizes, 2)) };
            double minsX[2] = { sb_min_w(minSizes, 1), sb_min_w(minSizes, 2) };
            sb_split_1d(work.y, work.h, gap, 2, &cfg->ratios[0], minsY, py, ph, ab);
            sb_split_1d(work.x, work.w, gap, 2, &cfg->ratios[1], minsX, px, pw, ab2);
            outPanes[0] = (SBRect){ work.x, py[0], work.w, ph[0] };
            outPanes[1] = (SBRect){ px[0],  py[1], pw[0],  ph[1] };
            outPanes[2] = (SBRect){ px[1],  py[1], pw[1],  ph[1] };
            if (outDividers) {
                double gy = py[0] + ph[0];
                double gx = px[0] + pw[0];
                outDividers[divCount++] = sb_make_hdiv(work.x, work.w, gy, py[1] - gy, 0, 0, 1, ab[0], 1.0 - ab[0]);
                outDividers[divCount++] = sb_make_vdiv(gx, px[1] - gx, py[1], ph[1], 1, 1, 2, ab2[0], 1.0 - ab2[0]);
            }
            if (outDividerCount) *outDividerCount = divCount;
            return 3;
        }

        case SBLayout4Grid: {
            double minsX[2] = {
                sb_max_d(sb_min_w(minSizes, 0), sb_min_w(minSizes, 2)),
                sb_max_d(sb_min_w(minSizes, 1), sb_min_w(minSizes, 3))
            };
            double minsYL[2] = { sb_min_h(minSizes, 0), sb_min_h(minSizes, 2) };
            double minsYR[2] = { sb_min_h(minSizes, 1), sb_min_h(minSizes, 3) };
            sb_split_1d(work.x, work.w, gap, 2, &cfg->ratios[0], minsX, px, pw, ab);

            double pyL[2], phL[2], pyR[2], phR[2], abL[2], abR[2];
            double rL = cfg->ratios[1];
            double rR = cfg->gridLinked ? cfg->ratios[1] : cfg->ratios[2];
            if (cfg->gridLinked) {
                double minsYAll[2] = { sb_max_d(minsYL[0], minsYR[0]), sb_max_d(minsYL[1], minsYR[1]) };
                sb_split_1d(work.y, work.h, gap, 2, &rL, minsYAll, pyL, phL, abL);
                pyR[0] = pyL[0]; pyR[1] = pyL[1];
                phR[0] = phL[0]; phR[1] = phL[1];
                abR[0] = abL[0];
            } else {
                sb_split_1d(work.y, work.h, gap, 2, &rL, minsYL, pyL, phL, abL);
                sb_split_1d(work.y, work.h, gap, 2, &rR, minsYR, pyR, phR, abR);
            }

            outPanes[0] = (SBRect){ px[0], pyL[0], pw[0], phL[0] };
            outPanes[1] = (SBRect){ px[1], pyR[0], pw[1], phR[0] };
            outPanes[2] = (SBRect){ px[0], pyL[1], pw[0], phL[1] };
            outPanes[3] = (SBRect){ px[1], pyR[1], pw[1], phR[1] };

            if (outDividers) {
                double gx = px[0] + pw[0];
                double gw = px[1] - gx;
                outDividers[divCount++] = sb_make_vdiv(gx, gw, work.y, work.h, 0, 0, 1, ab[0], 1.0 - ab[0]);

                if (cfg->gridLinked) {
                    double gy = pyL[0] + phL[0];
                    double gh = pyL[1] - gy;
                    outDividers[divCount++] = sb_make_hdiv(work.x, work.w, gy, gh, 1, 0, 2, abL[0], 1.0 - abL[0]);

                    // Center 2D Cross Handle
                    SBDividerSpec cross;
                    memset(&cross, 0, sizeof(cross));
                    cross.axis = SBDividerCross;
                    double cx = gx + gw * 0.5;
                    double cy = gy + gh * 0.5;
                    cross.visualRect = (SBRect){ round(cx - 7.0), round(cy - 7.0), 14.0, 14.0 };
                    cross.hitRect = (SBRect){ round(cx - kSBCrossHandleSize * 0.5),
                                              round(cy - kSBCrossHandleSize * 0.5),
                                              kSBCrossHandleSize, kSBCrossHandleSize };
                    cross.ratioIndex = 0;
                    cross.ratioIndexY = 1;
                    cross.paneA = 0;
                    cross.paneB = 3;
                    cross.pctA = (int)llround(ab[0] * 100.0);
                    cross.pctB = (int)llround(abL[0] * 100.0);
                    outDividers[divCount++] = cross;
                } else {
                    double gyL = pyL[0] + phL[0];
                    double gyR = pyR[0] + phR[0];
                    SBDividerSpec dL = sb_make_hdiv(px[0], pw[0], gyL, pyL[1] - gyL, 1, 0, 2, abL[0], 1.0 - abL[0]);
                    dL.isLeftHalf = true;
                    SBDividerSpec dR = sb_make_hdiv(px[1], pw[1], gyR, pyR[1] - gyR, 2, 1, 3, abR[0], 1.0 - abR[0]);
                    dR.isRightHalf = true;
                    outDividers[divCount++] = dL;
                    outDividers[divCount++] = dR;
                }
            }
            if (outDividerCount) *outDividerCount = divCount;
            return 4;
        }

        case SBLayout4MainLeft: {
            double rightMinW = sb_max_d(sb_min_w(minSizes, 1),
                                        sb_max_d(sb_min_w(minSizes, 2), sb_min_w(minSizes, 3)));
            double minsX[2] = { sb_min_w(minSizes, 0), rightMinW };
            double minsY[3] = { sb_min_h(minSizes, 1), sb_min_h(minSizes, 2), sb_min_h(minSizes, 3) };
            sb_split_1d(work.x, work.w, gap, 2, &cfg->ratios[0], minsX, px, pw, ab);
            sb_split_1d(work.y, work.h, gap, 3, &cfg->ratios[1], minsY, py, ph, ab2);
            outPanes[0] = (SBRect){ px[0], work.y, pw[0], work.h };
            outPanes[1] = (SBRect){ px[1], py[0],  pw[1], ph[0] };
            outPanes[2] = (SBRect){ px[1], py[1],  pw[1], ph[1] };
            outPanes[3] = (SBRect){ px[1], py[2],  pw[1], ph[2] };
            if (outDividers) {
                double gx = px[0] + pw[0];
                double gy0 = py[0] + ph[0];
                double gy1 = py[1] + ph[1];
                outDividers[divCount++] = sb_make_vdiv(gx, px[1] - gx, work.y, work.h, 0, 0, 1, ab[0], 1.0 - ab[0]);
                outDividers[divCount++] = sb_make_hdiv(px[1], pw[1], gy0, py[1] - gy0, 1, 1, 2, ab2[0], ab2[1] - ab2[0]);
                outDividers[divCount++] = sb_make_hdiv(px[1], pw[1], gy1, py[2] - gy1, 2, 2, 3, ab2[1] - ab2[0], 1.0 - ab2[1]);
            }
            if (outDividerCount) *outDividerCount = divCount;
            return 4;
        }

        case SBLayout4Cols: {
            double mins[4] = {
                sb_min_w(minSizes, 0), sb_min_w(minSizes, 1),
                sb_min_w(minSizes, 2), sb_min_w(minSizes, 3)
            };
            sb_split_1d(work.x, work.w, gap, 4, &cfg->ratios[0], mins, px, pw, ab);
            for (int i = 0; i < 4; i++) {
                outPanes[i] = (SBRect){ px[i], work.y, pw[i], work.h };
            }
            if (outDividers) {
                double g0 = px[0] + pw[0];
                double g1 = px[1] + pw[1];
                double g2 = px[2] + pw[2];
                outDividers[divCount++] = sb_make_vdiv(g0, px[1] - g0, work.y, work.h, 0, 0, 1, ab[0], ab[1] - ab[0]);
                outDividers[divCount++] = sb_make_vdiv(g1, px[2] - g1, work.y, work.h, 1, 1, 2, ab[1] - ab[0], ab[2] - ab[1]);
                outDividers[divCount++] = sb_make_vdiv(g2, px[3] - g2, work.y, work.h, 2, 2, 3, ab[2] - ab[1], 1.0 - ab[2]);
            }
            if (outDividerCount) *outDividerCount = divCount;
            return 4;
        }

        default:
            return 0;
    }
}

// -----------------------------------------------------------------------------
// Interactive Divider Dragging & Keyboard Nudging
// -----------------------------------------------------------------------------

static void sb_normalize_config_ratios(SBLayoutConfig *cfg, SBRect container, const SBSize *minSizes) {
    SBRect work = sb_work_rect(container, cfg->outerPadding);
    int gap = sb_clamp_gap(cfg->innerGap);
    double p[4], s[4], ab[3];

    switch (cfg->type) {
        case SBLayout2Cols: {
            double m[2] = { sb_min_w(minSizes, 0), sb_min_w(minSizes, 1) };
            sb_split_1d(work.x, work.w, gap, 2, &cfg->ratios[0], m, p, s, ab);
            cfg->ratios[0] = ab[0];
            break;
        }
        case SBLayout2Rows: {
            double m[2] = { sb_min_h(minSizes, 0), sb_min_h(minSizes, 1) };
            sb_split_1d(work.y, work.h, gap, 2, &cfg->ratios[0], m, p, s, ab);
            cfg->ratios[0] = ab[0];
            break;
        }
        case SBLayout3Cols: {
            double m[3] = { sb_min_w(minSizes, 0), sb_min_w(minSizes, 1), sb_min_w(minSizes, 2) };
            sb_split_1d(work.x, work.w, gap, 3, &cfg->ratios[0], m, p, s, ab);
            cfg->ratios[0] = ab[0];
            cfg->ratios[1] = ab[1];
            break;
        }
        case SBLayout3MainLeft: {
            double mx[2] = { sb_min_w(minSizes, 0), sb_max_d(sb_min_w(minSizes, 1), sb_min_w(minSizes, 2)) };
            double my[2] = { sb_min_h(minSizes, 1), sb_min_h(minSizes, 2) };
            sb_split_1d(work.x, work.w, gap, 2, &cfg->ratios[0], mx, p, s, ab);
            cfg->ratios[0] = ab[0];
            sb_split_1d(work.y, work.h, gap, 2, &cfg->ratios[1], my, p, s, ab);
            cfg->ratios[1] = ab[0];
            break;
        }
        case SBLayout3MainRight: {
            double mx[2] = { sb_max_d(sb_min_w(minSizes, 0), sb_min_w(minSizes, 1)), sb_min_w(minSizes, 2) };
            double my[2] = { sb_min_h(minSizes, 0), sb_min_h(minSizes, 1) };
            sb_split_1d(work.x, work.w, gap, 2, &cfg->ratios[0], mx, p, s, ab);
            cfg->ratios[0] = ab[0];
            sb_split_1d(work.y, work.h, gap, 2, &cfg->ratios[1], my, p, s, ab);
            cfg->ratios[1] = ab[0];
            break;
        }
        case SBLayout3MainTop: {
            double my[2] = { sb_min_h(minSizes, 0), sb_max_d(sb_min_h(minSizes, 1), sb_min_h(minSizes, 2)) };
            double mx[2] = { sb_min_w(minSizes, 1), sb_min_w(minSizes, 2) };
            sb_split_1d(work.y, work.h, gap, 2, &cfg->ratios[0], my, p, s, ab);
            cfg->ratios[0] = ab[0];
            sb_split_1d(work.x, work.w, gap, 2, &cfg->ratios[1], mx, p, s, ab);
            cfg->ratios[1] = ab[0];
            break;
        }
        case SBLayout4Grid: {
            double mx[2] = {
                sb_max_d(sb_min_w(minSizes, 0), sb_min_w(minSizes, 2)),
                sb_max_d(sb_min_w(minSizes, 1), sb_min_w(minSizes, 3))
            };
            double myL[2] = { sb_min_h(minSizes, 0), sb_min_h(minSizes, 2) };
            double myR[2] = { sb_min_h(minSizes, 1), sb_min_h(minSizes, 3) };
            sb_split_1d(work.x, work.w, gap, 2, &cfg->ratios[0], mx, p, s, ab);
            cfg->ratios[0] = ab[0];
            if (cfg->gridLinked) {
                double my[2] = { sb_max_d(myL[0], myR[0]), sb_max_d(myL[1], myR[1]) };
                sb_split_1d(work.y, work.h, gap, 2, &cfg->ratios[1], my, p, s, ab);
                cfg->ratios[1] = ab[0];
                cfg->ratios[2] = ab[0];
            } else {
                sb_split_1d(work.y, work.h, gap, 2, &cfg->ratios[1], myL, p, s, ab);
                cfg->ratios[1] = ab[0];
                sb_split_1d(work.y, work.h, gap, 2, &cfg->ratios[2], myR, p, s, ab);
                cfg->ratios[2] = ab[0];
            }
            break;
        }
        case SBLayout4MainLeft: {
            double rMinW = sb_max_d(sb_min_w(minSizes, 1),
                                    sb_max_d(sb_min_w(minSizes, 2), sb_min_w(minSizes, 3)));
            double mx[2] = { sb_min_w(minSizes, 0), rMinW };
            double my[3] = { sb_min_h(minSizes, 1), sb_min_h(minSizes, 2), sb_min_h(minSizes, 3) };
            sb_split_1d(work.x, work.w, gap, 2, &cfg->ratios[0], mx, p, s, ab);
            cfg->ratios[0] = ab[0];
            sb_split_1d(work.y, work.h, gap, 3, &cfg->ratios[1], my, p, s, ab);
            cfg->ratios[1] = ab[0];
            cfg->ratios[2] = ab[1];
            break;
        }
        case SBLayout4Cols: {
            double m[4] = {
                sb_min_w(minSizes, 0), sb_min_w(minSizes, 1),
                sb_min_w(minSizes, 2), sb_min_w(minSizes, 3)
            };
            sb_split_1d(work.x, work.w, gap, 4, &cfg->ratios[0], m, p, s, ab);
            cfg->ratios[0] = ab[0];
            cfg->ratios[1] = ab[1];
            cfg->ratios[2] = ab[2];
            break;
        }
        default:
            break;
    }
}

static double sb_pointer_to_ratio_1d(double pointer, double start, double total, int gap, int k, int divIdx) {
    double g = (double)sb_clamp_gap(gap);
    if (total <= (double)(k - 1) * g + (double)k * 20.0) g = 0.0;
    double avail = sb_max_d(1.0, total - (double)(k - 1) * g);
    // Divider divIdx center is at start + b * avail + divIdx * g + g * 0.5
    double raw = (pointer - start - ((double)divIdx + 0.5) * g) / avail;
    return sb_clamp_d(raw, 0.02, 0.98);
}

bool sb_layout_drag_divider(SBLayoutConfig *cfg,
                            int dividerIndex,
                            SBRect container,
                            double pointerX,
                            double pointerY,
                            bool altHeld,
                            bool shiftHeld,
                            bool magneticSnap,
                            const SBSize *minSizes,
                            bool *outSnapped) {
    if (outSnapped) *outSnapped = false;
    if (!cfg || container.w < 40.0 || container.h < 40.0) return false;

    SBRect panes[kSBMaxPanes];
    SBDividerSpec divs[kSBMaxDividers];
    int divCount = 0;
    if (sb_layout_compute(cfg, container, minSizes, panes, divs, &divCount) <= 0) return false;
    if (dividerIndex < 0 || dividerIndex >= divCount) return false;

    SBLayoutConfig before = *cfg;
    SBRect work = sb_work_rect(container, cfg->outerPadding);
    int gap = sb_clamp_gap(cfg->innerGap);
    SBDividerSpec d = divs[dividerIndex];
    bool doSnap = magneticSnap && !shiftHeld;
    bool snappedA = false, snappedB = false;

    if (d.axis == SBDividerCross && cfg->type == SBLayout4Grid) {
        double rx = sb_pointer_to_ratio_1d(pointerX, work.x, work.w, gap, 2, 0);
        double ry = sb_pointer_to_ratio_1d(pointerY, work.y, work.h, gap, 2, 0);
        rx = sb_apply_magnetic_snap(rx, doSnap, &snappedA);
        ry = sb_apply_magnetic_snap(ry, doSnap, &snappedB);
        cfg->ratios[0] = rx;
        cfg->ratios[1] = ry;
        cfg->ratios[2] = ry;
        cfg->gridLinked = true;
    } else if (d.axis == SBDividerVertical) {
        int k = 2;
        int div1d = 0;
        if (cfg->type == SBLayout3Cols) { k = 3; div1d = d.ratioIndex; }
        else if (cfg->type == SBLayout4Cols) { k = 4; div1d = d.ratioIndex; }
        double r = sb_pointer_to_ratio_1d(pointerX, work.x, work.w, gap, k, div1d);
        r = sb_apply_magnetic_snap(r, doSnap, &snappedA);
        if (d.ratioIndex >= 0 && d.ratioIndex < 3) {
            cfg->ratios[d.ratioIndex] = r;
        }
    } else if (d.axis == SBDividerHorizontal) {
        int k = (cfg->type == SBLayout4MainLeft) ? 3 : 2;
        int div1d = (cfg->type == SBLayout4MainLeft) ? (d.ratioIndex - 1) : 0;
        double r = sb_pointer_to_ratio_1d(pointerY, work.y, work.h, gap, k, div1d);
        r = sb_apply_magnetic_snap(r, doSnap, &snappedA);

        if (cfg->type == SBLayout4Grid) {
            if (cfg->gridLinked && altHeld) {
                // Option-drag unlinks left and right row splits
                cfg->gridLinked = false;
                double vSplitX = divs[0].visualRect.x + divs[0].visualRect.w * 0.5;
                if (pointerX < vSplitX) cfg->ratios[1] = r;
                else cfg->ratios[2] = r;
            } else if (cfg->gridLinked) {
                cfg->ratios[1] = r;
                cfg->ratios[2] = r;
            } else {
                if (d.ratioIndex == 1) {
                    cfg->ratios[1] = r;
                    if (doSnap && fabs(cfg->ratios[1] - cfg->ratios[2]) <= kSBMagneticThreshold) {
                        cfg->ratios[1] = cfg->ratios[2];
                        cfg->gridLinked = true;
                        snappedA = true;
                    }
                } else if (d.ratioIndex == 2) {
                    cfg->ratios[2] = r;
                    if (doSnap && fabs(cfg->ratios[2] - cfg->ratios[1]) <= kSBMagneticThreshold) {
                        cfg->ratios[2] = cfg->ratios[1];
                        cfg->gridLinked = true;
                        snappedA = true;
                    }
                }
            }
        } else if (d.ratioIndex >= 0 && d.ratioIndex < 3) {
            cfg->ratios[d.ratioIndex] = r;
        }
    }

    sb_normalize_config_ratios(cfg, container, minSizes);
    if (outSnapped) *outSnapped = (snappedA || snappedB);

    return (fabs(cfg->ratios[0] - before.ratios[0]) > 1e-6 ||
            fabs(cfg->ratios[1] - before.ratios[1]) > 1e-6 ||
            fabs(cfg->ratios[2] - before.ratios[2]) > 1e-6 ||
            cfg->gridLinked != before.gridLinked);
}

bool sb_layout_nudge(SBLayoutConfig *cfg,
                     int dx,
                     int dy,
                     double step,
                     SBRect container,
                     const SBSize *minSizes) {
    if (!cfg || (dx == 0 && dy == 0) || step <= 0.0) return false;
    SBLayoutConfig before = *cfg;

    double deltaX = (dx > 0 ? step : (dx < 0 ? -step : 0.0));
    double deltaY = (dy > 0 ? step : (dy < 0 ? -step : 0.0));

    switch (cfg->type) {
        case SBLayout2Cols:
            cfg->ratios[0] += deltaX;
            break;
        case SBLayout2Rows:
            cfg->ratios[0] += deltaY;
            break;
        case SBLayout3Cols:
            if (deltaX != 0.0) {
                cfg->ratios[0] += deltaX;
                cfg->ratios[1] += deltaX * 0.5;
            }
            break;
        case SBLayout3MainLeft:
        case SBLayout3MainRight:
            cfg->ratios[0] += deltaX;
            cfg->ratios[1] += deltaY;
            break;
        case SBLayout3MainTop:
            cfg->ratios[0] += deltaY;
            cfg->ratios[1] += deltaX;
            break;
        case SBLayout4Grid:
            cfg->ratios[0] += deltaX;
            cfg->ratios[1] += deltaY;
            cfg->ratios[2] += deltaY;
            break;
        case SBLayout4MainLeft:
            cfg->ratios[0] += deltaX;
            if (deltaY != 0.0) {
                cfg->ratios[1] += deltaY;
                cfg->ratios[2] += deltaY * 0.5;
            }
            break;
        case SBLayout4Cols:
            if (deltaX != 0.0) {
                cfg->ratios[0] += deltaX;
                cfg->ratios[1] += deltaX * 0.66;
                cfg->ratios[2] += deltaX * 0.33;
            }
            break;
        default:
            break;
    }

    sb_normalize_config_ratios(cfg, container, minSizes);
    return (fabs(cfg->ratios[0] - before.ratios[0]) > 1e-6 ||
            fabs(cfg->ratios[1] - before.ratios[1]) > 1e-6 ||
            fabs(cfg->ratios[2] - before.ratios[2]) > 1e-6);
}

// -----------------------------------------------------------------------------
// Custom Preset Store & Atomic 0600 Binary Persistence
// -----------------------------------------------------------------------------

typedef struct {
    uint32_t magic;
    uint32_t version;
    uint32_t count;
    uint32_t nextId;
} SBPresetFileHeader;

typedef struct {
    uint32_t id;
    uint32_t layoutType;
    uint32_t flags;
    int32_t  innerGap;
    int32_t  outerPadding;
    double   ratios[3];
    char     name[32];
} SBPresetDiskRecord;

static bool write_all(int fd, const void *buf, size_t len) {
    const uint8_t *p = (const uint8_t *)buf;
    size_t rem = len;
    while (rem > 0) {
        ssize_t w = write(fd, p, rem);
        if (w < 0) {
            if (errno == EINTR) continue;
            return false;
        }
        p += (size_t)w;
        rem -= (size_t)w;
    }
    return true;
}

static bool read_all(int fd, void *buf, size_t len) {
    uint8_t *p = (uint8_t *)buf;
    size_t rem = len;
    while (rem > 0) {
        ssize_t r = read(fd, p, rem);
        if (r < 0) {
            if (errno == EINTR) continue;
            return false;
        }
        if (r == 0) return false;
        p += (size_t)r;
        rem -= (size_t)r;
    }
    return true;
}

void sb_presets_init(SBCustomPresetStore *store) {
    if (!store) return;
    memset(store, 0, sizeof(*store));
    store->nextId = 1;
}

bool sb_presets_add(SBCustomPresetStore *store, const char *name, const SBLayoutConfig *cfg) {
    if (!store || !cfg) return false;
    if (store->count >= kSBMaxCustomPresets) {
        // Evict oldest preset to make room
        memmove(&store->items[0], &store->items[1],
                sizeof(SBCustomPreset) * (kSBMaxCustomPresets - 1));
        store->count = kSBMaxCustomPresets - 1;
    }

    SBCustomPreset *dst = &store->items[store->count++];
    memset(dst, 0, sizeof(*dst));
    dst->id = store->nextId++;
    if (store->nextId == 0) store->nextId = 1;
    dst->config = *cfg;

    if (name && name[0]) {
        strlcpy(dst->name, name, sizeof(dst->name));
    } else {
        char sum[24];
        sb_layout_format_summary(cfg, sum, sizeof(sum));
        snprintf(dst->name, sizeof(dst->name), "%s %s", sb_layout_short_name(cfg->type), sum);
    }
    return true;
}

bool sb_presets_delete(SBCustomPresetStore *store, uint32_t presetId) {
    if (!store || presetId == 0) return false;
    for (size_t i = 0; i < store->count; i++) {
        if (store->items[i].id == presetId) {
            if (i + 1 < store->count) {
                memmove(&store->items[i], &store->items[i + 1],
                        sizeof(SBCustomPreset) * (store->count - i - 1));
            }
            store->count--;
            return true;
        }
    }
    return false;
}

bool sb_presets_save_file(const SBCustomPresetStore *store, const char *path) {
    if (!store || !path || !path[0]) return false;

    char dir[1024];
    strlcpy(dir, path, sizeof(dir));
    char *slash = strrchr(dir, '/');
    if (slash && slash != dir) {
        *slash = '\0';
        mkdir(dir, 0700);
    }

    char tmpPath[1040];
    int n = snprintf(tmpPath, sizeof(tmpPath), "%s.tmp", path);
    if (n <= 0 || (size_t)n >= sizeof(tmpPath)) return false;

    int fd = open(tmpPath, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0600);
    if (fd < 0) return false;

    SBPresetFileHeader hdr;
    hdr.magic = SB_PRESET_MAGIC;
    hdr.version = SB_PRESET_VERSION;
    hdr.count = (uint32_t)store->count;
    hdr.nextId = store->nextId;

    bool ok = write_all(fd, &hdr, sizeof(hdr));
    for (size_t i = 0; ok && i < store->count; i++) {
        const SBCustomPreset *p = &store->items[i];
        SBPresetDiskRecord rec;
        memset(&rec, 0, sizeof(rec));
        rec.id = p->id;
        rec.layoutType = (uint32_t)p->config.type;
        rec.flags = p->config.gridLinked ? 1u : 0u;
        rec.innerGap = p->config.innerGap;
        rec.outerPadding = p->config.outerPadding;
        rec.ratios[0] = p->config.ratios[0];
        rec.ratios[1] = p->config.ratios[1];
        rec.ratios[2] = p->config.ratios[2];
        memcpy(rec.name, p->name, sizeof(rec.name));
        ok = write_all(fd, &rec, sizeof(rec));
    }

    if (ok && fsync(fd) != 0) ok = false;
    close(fd);

    if (!ok || rename(tmpPath, path) != 0) {
        unlink(tmpPath);
        return false;
    }
    return true;
}

bool sb_presets_load_file(SBCustomPresetStore *store, const char *path) {
    if (!store || !path || !path[0]) return false;

    int fd = open(path, O_RDONLY | O_NOFOLLOW);
    if (fd < 0) return false;

    SBPresetFileHeader hdr;
    if (!read_all(fd, &hdr, sizeof(hdr)) ||
        hdr.magic != SB_PRESET_MAGIC ||
        hdr.version != SB_PRESET_VERSION ||
        hdr.count > kSBMaxCustomPresets) {
        close(fd);
        return false;
    }

    SBCustomPresetStore loaded;
    sb_presets_init(&loaded);
    loaded.nextId = (hdr.nextId > 0) ? hdr.nextId : 1;

    bool ok = true;
    for (uint32_t i = 0; i < hdr.count; i++) {
        SBPresetDiskRecord rec;
        if (!read_all(fd, &rec, sizeof(rec)) || rec.layoutType >= SBLayoutCount) {
            ok = false;
            break;
        }
        SBCustomPreset *dst = &loaded.items[loaded.count++];
        dst->id = rec.id;
        dst->config.type = (SBLayoutType)rec.layoutType;
        dst->config.gridLinked = (rec.flags & 1u) != 0;
        dst->config.innerGap = sb_clamp_gap(rec.innerGap);
        dst->config.outerPadding = sb_clamp_padding(rec.outerPadding);
        for (int j = 0; j < 3; j++) {
            double r = rec.ratios[j];
            if (!(r == r) || r < 0.05 || r > 0.95) r = 0.50;
            dst->config.ratios[j] = r;
        }
        memcpy(dst->name, rec.name, sizeof(dst->name));
        dst->name[sizeof(dst->name) - 1] = '\0';
        if (dst->id >= loaded.nextId) loaded.nextId = dst->id + 1;
    }

    close(fd);
    if (!ok) return false;
    *store = loaded;
    return true;
}

// -----------------------------------------------------------------------------
// Undo Stack
// -----------------------------------------------------------------------------

void sb_undo_init(SBUndoStack *stack) {
    if (!stack) return;
    memset(stack, 0, sizeof(*stack));
}

void sb_undo_push(SBUndoStack *stack, const SBUndoSnapshot *snap) {
    if (!stack || !snap || snap->count <= 0) return;
    if (stack->count >= kSBUndoCapacity) {
        memmove(&stack->items[0], &stack->items[1],
                sizeof(SBUndoSnapshot) * (kSBUndoCapacity - 1));
        stack->count = kSBUndoCapacity - 1;
    }
    stack->items[stack->count++] = *snap;
}

bool sb_undo_pop(SBUndoStack *stack, SBUndoSnapshot *outSnap) {
    if (!stack || stack->count == 0) return false;
    stack->count--;
    if (outSnap) *outSnap = stack->items[stack->count];
    return true;
}

bool sb_undo_can_pop(const SBUndoStack *stack) {
    return (stack && stack->count > 0);
}

// -----------------------------------------------------------------------------
// splitbar:// URL Scheme Parser
// -----------------------------------------------------------------------------

static bool sb_parse_layout_slug(const char *s, SBLayoutType *outType) {
    if (!s || !outType) return false;
    if (strcasecmp(s, "2") == 0 || strcasecmp(s, "2cols") == 0 || strcasecmp(s, "columns") == 0) {
        *outType = SBLayout2Cols; return true;
    }
    if (strcasecmp(s, "2rows") == 0 || strcasecmp(s, "rows") == 0) {
        *outType = SBLayout2Rows; return true;
    }
    if (strcasecmp(s, "3") == 0 || strcasecmp(s, "3cols") == 0) {
        *outType = SBLayout3Cols; return true;
    }
    if (strcasecmp(s, "main-left") == 0 || strcasecmp(s, "3main-left") == 0) {
        *outType = SBLayout3MainLeft; return true;
    }
    if (strcasecmp(s, "main-right") == 0 || strcasecmp(s, "3main-right") == 0) {
        *outType = SBLayout3MainRight; return true;
    }
    if (strcasecmp(s, "main-top") == 0 || strcasecmp(s, "3main-top") == 0) {
        *outType = SBLayout3MainTop; return true;
    }
    if (strcasecmp(s, "4") == 0 || strcasecmp(s, "grid") == 0 || strcasecmp(s, "2x2") == 0) {
        *outType = SBLayout4Grid; return true;
    }
    if (strcasecmp(s, "4main-left") == 0) {
        *outType = SBLayout4MainLeft; return true;
    }
    if (strcasecmp(s, "4cols") == 0) {
        *outType = SBLayout4Cols; return true;
    }
    return false;
}

static bool sb_parse_ratios_query(const char *q, double outRatios[3], int *outCount) {
    if (!q || !outRatios || !outCount) return false;
    const char *p = strstr(q, "ratios=");
    if (!p) return false;
    p += 7;

    double vals[4];
    int count = 0;
    while (*p && *p != '&' && count < 4) {
        char *end = NULL;
        double v = strtod(p, &end);
        if (end == p || !(v == v) || v <= 0.0 || v > 100.0) return false;
        vals[count++] = v;
        p = end;
        if (*p == ',') p++;
        else if (*p && *p != '&') return false;
    }
    if (count < 1) return false;

    // Interpret either as percentages summing to ~100 (e.g. 60,40 or 50,25,25) or normalized boundaries (0.60)
    if (count == 1) {
        double r = vals[0] > 1.0 ? (vals[0] / 100.0) : vals[0];
        if (r <= 0.05 || r >= 0.95) return false;
        outRatios[0] = r;
        *outCount = 1;
        return true;
    }

    double sum = 0.0;
    for (int i = 0; i < count; i++) sum += vals[i];
    if (sum <= 0.0) return false;

    // Convert segment weights (e.g. 60,40 or 50,25,25 or 40,20,20,20) into cumulative boundaries
    double cum = 0.0;
    int boundaries = count - 1;
    if (boundaries > 3) boundaries = 3;
    for (int i = 0; i < boundaries; i++) {
        cum += vals[i] / sum;
        outRatios[i] = sb_clamp_d(cum, 0.05, 0.95);
    }
    *outCount = boundaries;
    return true;
}

bool sb_parse_url_command(const char *url, SBURLCommand *outCmd) {
    if (!url || !outCmd) return false;
    memset(outCmd, 0, sizeof(*outCmd));

    static const char *const kPrefix = "splitbar://";
    const size_t prefLen = strlen(kPrefix);
    if (strncasecmp(url, kPrefix, prefLen) != 0) return false;

    const char *rest = url + prefLen;
    while (*rest == '/') rest++;

    const char *query = strchr(rest, '?');
    const char *pathEnd = query ? query : (rest + strlen(rest));

    // Extract command and optional sub-argument
    const char *slash = memchr(rest, '/', (size_t)(pathEnd - rest));
    size_t cmdLen = slash ? (size_t)(slash - rest) : (size_t)(pathEnd - rest);
    if (cmdLen == 0 || cmdLen >= 32) return false;

    char cmd[32];
    memcpy(cmd, rest, cmdLen);
    cmd[cmdLen] = '\0';

    char arg[32] = {0};
    if (slash) {
        const char *argStart = slash + 1;
        while (argStart < pathEnd && *argStart == '/') argStart++;
        const char *argEnd = pathEnd;
        while (argEnd > argStart && *(argEnd - 1) == '/') argEnd--;
        size_t argLen = (size_t)(argEnd - argStart);
        if (argLen >= sizeof(arg)) return false;
        memcpy(arg, argStart, argLen);
        arg[argLen] = '\0';
    }

    if (strcasecmp(cmd, "open") == 0 && arg[0] == '\0') {
        outCmd->action = SBURLActionOpen;
        return true;
    }
    if (strcasecmp(cmd, "equalize") == 0 && arg[0] == '\0') {
        outCmd->action = SBURLActionEqualize;
        return true;
    }
    if (strcasecmp(cmd, "swap") == 0 && arg[0] == '\0') {
        outCmd->action = SBURLActionSwap;
        return true;
    }
    if (strcasecmp(cmd, "undo") == 0 && arg[0] == '\0') {
        outCmd->action = SBURLActionUndo;
        return true;
    }
    if ((strcasecmp(cmd, "release") == 0 || strcasecmp(cmd, "clear") == 0) && arg[0] == '\0') {
        outCmd->action = SBURLActionRelease;
        return true;
    }
    if (strcasecmp(cmd, "split") == 0) {
        SBLayoutType lt = SBLayout2Cols;
        if (arg[0] != '\0') {
            if (!sb_parse_layout_slug(arg, &lt)) return false;
        }
        outCmd->action = SBURLActionSplit;
        outCmd->layoutType = lt;
        if (query && query[1]) {
            if (sb_parse_ratios_query(query + 1, outCmd->ratios, &outCmd->ratioCount)) {
                outCmd->hasCustomRatios = true;
            }
        }
        return true;
    }
    return false;
}

void sb_build_lock_path(char *out, size_t cap) {
    if (!out || cap == 0) return;
    char tmpDir[256];
    size_t n = confstr(_CS_DARWIN_USER_TEMP_DIR, tmpDir, sizeof(tmpDir));
    if (n > 0 && n < sizeof(tmpDir)) {
        size_t len = strlen(tmpDir);
        while (len > 1 && tmpDir[len - 1] == '/') tmpDir[--len] = '\0';
        snprintf(out, cap, "%s/splitbar.lock", tmpDir);
    } else {
        snprintf(out, cap, "/tmp/splitbar-%u.lock", (unsigned)getuid());
    }
}

// -----------------------------------------------------------------------------
// Out-of-Process Update Check (zero CFNetwork / NSURLSession in RAM)
// -----------------------------------------------------------------------------

bool sb_parse_semver(const char *s, int *maj, int *min, int *pat) {
    if (!s || !maj || !min || !pat) return false;
    if (*s == 'v' || *s == 'V') s++;
    char *e1 = NULL, *e2 = NULL, *e3 = NULL;
    long a = strtol(s, &e1, 10);
    if (e1 == s || *e1 != '.' || a < 0 || a > 999) return false;
    long b = strtol(e1 + 1, &e2, 10);
    if (e2 == e1 + 1 || b < 0 || b > 999) return false;
    long c = 0;
    if (*e2 == '.') {
        c = strtol(e2 + 1, &e3, 10);
        if (e3 == e2 + 1 || (*e3 != '\0' && *e3 != '\r' && *e3 != '\n') || c < 0 || c > 999) return false;
    } else if (*e2 != '\0' && *e2 != '\r' && *e2 != '\n') {
        return false;
    }
    *maj = (int)a;
    *min = (int)b;
    *pat = (int)c;
    return true;
}

bool sb_is_version_newer(const char *candidate, const char *current) {
    int c1 = 0, c2 = 0, c3 = 0, r1 = 0, r2 = 0, r3 = 0;
    if (!sb_parse_semver(candidate, &c1, &c2, &c3) || !sb_parse_semver(current, &r1, &r2, &r3)) {
        return false;
    }
    if (c1 != r1) return c1 > r1;
    if (c2 != r2) return c2 > r2;
    return c3 > r3;
}

bool sb_extract_github_release_tag(const char *headers, char outTag[16]) {
    if (!headers || !outTag) return false;
    const size_t prefixLen = sizeof(kSBReleaseTagPrefix) - 1;
    const char *p = headers;
    while (*p) {
        const char *lineEnd = strchr(p, '\n');
        size_t lineLen = lineEnd ? (size_t)(lineEnd - p) : strlen(p);
        if (lineLen > 9 && strncasecmp(p, "location:", 9) == 0) {
            const char *v = p + 9;
            const char *limit = p + lineLen;
            while (v < limit && (*v == ' ' || *v == '\t')) v++;
            if ((size_t)(limit - v) > prefixLen && strncmp(v, kSBReleaseTagPrefix, prefixLen) == 0) {
                const char *tagStart = v + prefixLen;
                size_t tagLen = 0;
                while (tagStart + tagLen < limit) {
                    char ch = tagStart[tagLen];
                    if (ch == '\r' || ch == '\n' || ch == ' ' || ch == '?' || ch == '#' || ch == '/') break;
                    tagLen++;
                }
                if (tagLen > 0 && tagLen < 16) {
                    char tmp[16];
                    memcpy(tmp, tagStart, tagLen);
                    tmp[tagLen] = '\0';
                    int a = 0, b = 0, c = 0;
                    if (sb_parse_semver(tmp, &a, &b, &c)) {
                        snprintf(outTag, 16, "v%d.%d.%d", a, b, c);
                        return true;
                    }
                }
            }
        }
        if (!lineEnd) break;
        p = lineEnd + 1;
    }
    return false;
}

bool sb_fetch_latest_version_sync(char outTag[16]) {
    if (!outTag) return false;
    int fds[2];
    if (pipe(fds) != 0) return false;

    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);
    posix_spawn_file_actions_adddup2(&actions, fds[1], STDOUT_FILENO);
    posix_spawn_file_actions_addclose(&actions, fds[0]);
    posix_spawn_file_actions_addclose(&actions, fds[1]);

    char *const argv[] = {
        (char *)"curl",
        (char *)"--proto", (char *)"=https",
        (char *)"--max-redirs", (char *)"0",
        (char *)"--connect-timeout", (char *)"4",
        (char *)"--max-time", (char *)"6",
        (char *)"-sI",
        (char *)kSBReleasesLatestURL,
        NULL
    };

    pid_t pid = 0;
    int rc = posix_spawn(&pid, "/usr/bin/curl", &actions, NULL, argv, NULL);
    posix_spawn_file_actions_destroy(&actions);
    close(fds[1]);

    if (rc != 0) {
        close(fds[0]);
        return false;
    }

    char buf[2048];
    size_t total = 0;
    while (total < sizeof(buf) - 1) {
        ssize_t n = read(fds[0], buf + total, sizeof(buf) - 1 - total);
        if (n <= 0) break;
        total += (size_t)n;
    }
    buf[total] = '\0';
    close(fds[0]);

    int status = 0;
    waitpid(pid, &status, 0);
    return sb_extract_github_release_tag(buf, outTag);
}
