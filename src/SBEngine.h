#ifndef SB_ENGINE_H
#define SB_ENGINE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// -----------------------------------------------------------------------------
// Constants & Limits
// -----------------------------------------------------------------------------

#define kSBMaxPanes           4
#define kSBMaxDividers        4
#define kSBMaxCustomPresets   8
#define kSBUndoCapacity       8
#define kSBMinPaneDefault     180.0
#define kSBMinHitThickness    12.0
#define kSBCrossHandleSize    22.0
#define kSBMagneticThreshold  0.015

#define kSBReleasesLatestURL  "https://github.com/mustafasahin0/SplitBar/releases/latest"
#define kSBReleaseTagPrefix   "https://github.com/mustafasahin0/SplitBar/releases/tag/"

// -----------------------------------------------------------------------------
// Enums & Core Geometry Structs
// -----------------------------------------------------------------------------

typedef enum {
    SBLayout2Cols      = 0,  // 1 | 2
    SBLayout2Rows      = 1,  // 1 / 2
    SBLayout3Cols      = 2,  // 1 | 2 | 3
    SBLayout3MainLeft  = 3,  // 1 | (2 / 3)
    SBLayout3MainRight = 4,  // (1 / 2) | 3
    SBLayout3MainTop   = 5,  // 1 / (2 | 3)
    SBLayout4Grid      = 6,  // 2 x 2
    SBLayout4MainLeft  = 7,  // 1 | (2 / 3 / 4)
    SBLayout4Cols      = 8,  // 1 | 2 | 3 | 4
    SBLayoutCount      = 9
} SBLayoutType;

typedef enum {
    SBDividerVertical   = 0,
    SBDividerHorizontal = 1,
    SBDividerCross      = 2
} SBDividerAxis;

typedef enum {
    SBResizeModeLive    = 0,
    SBResizeModeOutline = 1
} SBResizeMode;

typedef enum {
    SBUpdateStateIdle      = 0,
    SBUpdateStateChecking  = 1,
    SBUpdateStateUpToDate  = 2,
    SBUpdateStateAvailable = 3,
    SBUpdateStateOffline   = 4
} SBUpdateCheckState;

typedef enum {
    SBURLActionNone     = 0,
    SBURLActionOpen     = 1,
    SBURLActionSplit    = 2,
    SBURLActionEqualize = 3,
    SBURLActionSwap     = 4,
    SBURLActionUndo     = 5,
    SBURLActionRelease  = 6
} SBURLAction;

typedef struct {
    double x;
    double y;
    double w;
    double h;
} SBRect;

typedef struct {
    double w;
    double h;
} SBSize;

typedef struct {
    SBLayoutType type;
    double       ratios[3];     // Normalized split positions in (0, 1)
    bool         gridLinked;    // 2x2 grid: keep left/right horizontal splits synced
    int          innerGap;      // 0..16 pt
    int          outerPadding;  // 0..16 pt
} SBLayoutConfig;

typedef struct {
    SBDividerAxis axis;
    SBRect        visualRect;   // Exact gutter rect in Quartz top-left display coords
    SBRect        hitRect;      // Grab target (>= 12pt thick even when innerGap == 0)
    int           ratioIndex;   // Primary ratio index (or X index for Cross)
    int           ratioIndexY;  // Y ratio index for Cross (-1 otherwise)
    int           paneA;        // Primary left/top pane index
    int           paneB;        // Primary right/bottom pane index
    int           pctA;         // Integer 0..100 for live drag badge
    int           pctB;         // Integer 0..100 for live drag badge
    bool          isLeftHalf;   // For unlinked 2x2 grid horizontal dividers
    bool          isRightHalf;
} SBDividerSpec;

typedef struct {
    char   label[24];
    double ratios[3];
    bool   gridLinked;
} SBQuickPreset;

typedef struct {
    uint32_t       id;
    char           name[32];
    SBLayoutConfig config;
} SBCustomPreset;

typedef struct {
    SBCustomPreset items[kSBMaxCustomPresets];
    size_t         count;
    uint32_t       nextId;
} SBCustomPresetStore;

typedef struct {
    int32_t  pid;
    uint32_t cgWindowId;
    SBRect   frame;
} SBUndoWindowEntry;

typedef struct {
    uint32_t          displayId;
    int               count;
    SBUndoWindowEntry entries[kSBMaxPanes];
} SBUndoSnapshot;

typedef struct {
    SBUndoSnapshot items[kSBUndoCapacity];
    size_t         count;
} SBUndoStack;

typedef struct {
    SBURLAction  action;
    SBLayoutType layoutType;
    bool         hasCustomRatios;
    double       ratios[3];
    int          ratioCount;
} SBURLCommand;

// -----------------------------------------------------------------------------
// Coordinate Transforms (Cocoa Bottom-Left <-> Quartz / AX Top-Left)
// -----------------------------------------------------------------------------

SBRect sb_cocoa_to_ax_rect(SBRect cocoaRect, double primaryDisplayHeight);
SBRect sb_ax_to_cocoa_rect(SBRect axRect, double primaryDisplayHeight);
double sb_rect_intersection_area(SBRect a, SBRect b);

// -----------------------------------------------------------------------------
// Layout Metadata, Defaults & Presets
// -----------------------------------------------------------------------------

int          sb_layout_pane_count(SBLayoutType type);
const char  *sb_layout_name(SBLayoutType type);
const char  *sb_layout_short_name(SBLayoutType type);
SBLayoutType sb_layout_default_for_pane_count(int paneCount);
int          sb_layouts_for_pane_count(int paneCount, SBLayoutType outTypes[4]);
int          sb_clamp_gap(int gap);
int          sb_clamp_padding(int padding);

SBLayoutConfig sb_layout_default_config(SBLayoutType type, int innerGap, int outerPadding);
void           sb_layout_equalize(SBLayoutConfig *cfg);
int            sb_layout_quick_presets(SBLayoutType type, SBQuickPreset outPresets[4]);
void           sb_layout_format_summary(const SBLayoutConfig *cfg, char *out, size_t cap);

// -----------------------------------------------------------------------------
// Layout Computation, Dragging & Keyboard Nudging
// -----------------------------------------------------------------------------

// Computes integer-snapped pane rects and divider specs in Quartz top-left coordinates.
// minSizes may be NULL (falls back to kSBMinPaneDefault).
// Returns pane count (2..4), or 0 on invalid input.
int sb_layout_compute(const SBLayoutConfig *cfg,
                      SBRect container,
                      const SBSize *minSizes,
                      SBRect outPanes[kSBMaxPanes],
                      SBDividerSpec outDividers[kSBMaxDividers],
                      int *outDividerCount);

// Updates cfg->ratios from a pointer drag on dividerIndex (in Quartz top-left coordinates).
// Sets *outSnapped if magnetic snap engaged. Returns true if config changed.
bool sb_layout_drag_divider(SBLayoutConfig *cfg,
                            int dividerIndex,
                            SBRect container,
                            double pointerX,
                            double pointerY,
                            bool altHeld,
                            bool shiftHeld,
                            bool magneticSnap,
                            const SBSize *minSizes,
                            bool *outSnapped);

// Nudges primary vertical (dx != 0) or horizontal (dy != 0) divider by step (e.g. +-0.05).
bool sb_layout_nudge(SBLayoutConfig *cfg,
                     int dx,
                     int dy,
                     double step,
                     SBRect container,
                     const SBSize *minSizes);

// -----------------------------------------------------------------------------
// Custom Preset Store & Atomic 0600 Binary Persistence
// -----------------------------------------------------------------------------

void sb_presets_init(SBCustomPresetStore *store);
bool sb_presets_add(SBCustomPresetStore *store, const char *name, const SBLayoutConfig *cfg);
bool sb_presets_delete(SBCustomPresetStore *store, uint32_t presetId);
bool sb_presets_save_file(const SBCustomPresetStore *store, const char *path);
bool sb_presets_load_file(SBCustomPresetStore *store, const char *path);

// -----------------------------------------------------------------------------
// Undo Stack
// -----------------------------------------------------------------------------

void sb_undo_init(SBUndoStack *stack);
void sb_undo_push(SBUndoStack *stack, const SBUndoSnapshot *snap);
bool sb_undo_pop(SBUndoStack *stack, SBUndoSnapshot *outSnap);
bool sb_undo_can_pop(const SBUndoStack *stack);

// -----------------------------------------------------------------------------
// URL Scheme Parser, Lock Path & Out-of-Process Update Check
// -----------------------------------------------------------------------------

bool sb_parse_url_command(const char *url, SBURLCommand *outCmd);
void sb_build_lock_path(char *out, size_t cap);

bool sb_parse_semver(const char *s, int *maj, int *min, int *pat);
bool sb_is_version_newer(const char *candidate, const char *current);
bool sb_extract_github_release_tag(const char *headers, char outTag[16]);
bool sb_fetch_latest_version_sync(char outTag[16]);

#ifdef __cplusplus
}
#endif

#endif // SB_ENGINE_H
