// torchlight_dll.cpp
// =====================================================================
// TORCHLIGHT'S NATIVE LIGHTING HOOK
// DLL, layout 20: 32,768 z-culled lights, overbright bloom + haze, bridge
// occupancy, cloud-driven dawn/dusk twilight, 18 material forms, lampposts.
//
// VERIFIED ENGINE NOTES (Layouts 7-20, DF 53.17):
//   * Overbright bloom: SDL_ComposeCustomBlendMode(DST_COLOR=7, ONE=2,
//     OP_ADD=1, ZERO=1, ONE=2, OP_ADD=1) -> dstRGB = dstRGB*(1+srcRGB).
//     Pure black undug rock (dst=0) stays pitch black (zero bleed). Optional
//     haze_strength adds SDL_BLENDMODE_ADD capped at ADD_HAZE_MAX = 60.
//   * Viewport z-culling: plan() builds a 16-bit z_present mask of visible
//     depth offsets; light_cells() skips off-level lights before touching
//     fields or light_hidden(), allowing MAX_LIGHTS = 32,768 cheaply.
//   * Open-space bridges/grates/hatches: leave tiletype == OpenSpace.
//     cell_class() stops downward walk when map_block.occupancy.building >= 2
//     (ignoring 0=None, 1=Planned) so bridges light on their own z-level.
//   * Twilight & clouds: dawn (phase < 0.5) uses cold blue stops, dusk uses
//     warm amber-orange; cloud cover shifts both toward pink (0.5) and purple
//     (1.0) with TWILIGHT_CLOUD_MUTES = 0.15; clouds_milli scales daytime dim
//     (up to 80%), moonlight hiding (90%), and clear-sky night dimming.
// =====================================================================
// WHAT: a standalone DLL that DF loads through its dfhooks chain loader
// (any dfhooks_<name>.dll in DF's folder), the same way Detailed Weather's
// and Stockhook's load. No DFHack link: internal/torchlight/native.lua
// hands it every address it needs (HOW IT TALKS TO LUA, below).
//
// IN PLAY:
//   * STAGE 3 (layout 1, 2026-12-15), a flat tint over the tiles DF
//     draws: under the UI, held through pans, zooms (16 to 56 px) and
//     level changes, clean on and off, consistent with Detailed Weather's
//     frost; 62 to 70 us a tinted frame, one 2.7 ms spike.
//   * STAGE 4 (layout 2): each tile lit as open sky (following the clock)
//     or indoors/underground (a fixed level), with soft edges. Night,
//     underground and fast dawn and dusk held; DF drew the whole view in
//     every one of 24186 frames, so nothing was ever redrawn here. Wrong:
//     every tile not open to the sky was dark, so tree trunks (under their
//     canopy) showed as dark blots by day and bright ones by night; rivers
//     were dark (the walk went down through the water to the bed); dawn and
//     dusk only changed the brightness, too sharp.
//   * STAGE 4B (layout 3): COVERED, LIQUIDS, TWILIGHT and THE CELL PROBE,
//     below. Blots and dark rivers gone; dawn and dusk smooth, the warming
//     "a nice effect"; 155 us a frame to plan, 208 to draw (8160 cells).
//   * STAGE 4C (layout 4): THE MOON, CLOUDS and the twilight spectrum
//     (TWILIGHT), below. Watched over 7-day cycles: the cloud cover strobed
//     the light, even at clouds 10. A game hour is about half a second of
//     play at 100 FPS, and the clouds over one world tile jump hour to hour
//     (stratus 0 to 3), so an hour's ease was no smoothing at all.
//   * STAGE 4D (same layout): the cover averaged over the world tiles round
//     the fort (sky.lua) and eased over game days, not an hour (CLOUDS).
//     No more strobing; cover sat round 0.5 and moved slowly.
//   * STAGE 5 (layout 5): TORCHES and FORCING, below. "Looks great": glow
//     stopping at walls, wall faces lit, new and full moon clearly apart.
//     The visible reach topped out near 10 tiles (the squared falloff left
//     the last tiles near nothing).
//   * STAGE 5B (layout 6): a straight falloff and radius up to 20
//     (TORCHES), and SEASONS, below.
//
// THE METHOD (lighting/HOOKS_53.17.md, read off the 53.17 exe)
// DF does not redraw the whole map every frame. renderer::display()
// compares each cell's layers with last frame's and calls
// update_viewport_tile (renderer vtable slot 4) only for the cells that
// changed (the levels below, then the main view, per cell); on a full
// redraw it blanks the screen and calls slot 4 for every cell. Either way
// it ends by jumping to update_all (slot 6), which draws the UI.
//   * SLOT 4: after DF draws a tile, a main viewport tile is noted.
//   * SLOT 6: before DF draws the UI, every noted tile is multiplied by its
//     light in one batched SDL call, then the UI draws on top untouched.
// A tile is lit exactly once each time DF draws it fresh, and a tile DF
// leaves alone keeps the light it got when it was drawn, so nothing
// stacks. dflight darkens the whole screen each frame over tiles DF did
// not redraw instead (its likely shudder).
//
// A CHANGE OF LIGHT, TILE BY TILE (stage 4): each tile's light is kept as
// its four corners' colours, both as wanted now (THE PLAN) and as it was
// last drawn with. In slot 6, a tile DF didn't redraw this frame whose
// wanted corners differ from its drawn ones is redrawn here: DF's own
// update_viewport_tile is called for it, levels below first, then the
// main view, exactly the order display() uses, from the buffers DF has
// just compared (a tile DF left alone holds what is on screen). Then it is
// lit with its new light. So dawn and dusk change only the tiles they
// touch, a frame at a time, and DF's data is never written.
// Turning the lighting on or off still asks DF for one full redraw
// (gps.force_full_display_count), the stage 3 way.
//
// THE PLAN (game thread, dfhooks_prerender, before DF draws): the view's
// corner and the map are read and each screen cell given a class from the
// tile shown there:
//   SKY      open to the sky (tile_designation.outside);
//   COVERED  not open to the sky, not underground: under a tree's canopy,
//            a roof, a bridge. Lit by the sky too (COVERED, stage 4B: the
//            trunks under every canopy showed as blots when they weren't);
//            Detailed Weather's shade already darkens covered ground;
//   UNDER    underground (tile_designation.subterranean): a fixed level.
// A cell whose tile is open (EMPTY or RAMP_TOP) shows the level below, so
// the walk goes down to the first solid tile, at most MOST_DEPTH levels,
// as Detailed Weather's snow walk does. LIQUIDS: a tile holding water or
// magma (flow_size above 0) is what DF shows, so the walk stops there
// (stage 4: rivers went dark, lit as their beds). The
// sky's colour comes from the clock (THE SKY); each cell gets its class's
// colour, and each corner the mean of the cells round it, so light fades
// over a tile at the edge of a roof rather than stepping.
//
// SEASONS (stage 5B): the day is longer in summer and shorter in winter.
// The share of the cycle that is day is 0.5 + season_swing * cos of the
// time of year, peaking at MIDSUMMER_DAY; sunrise and sunset sit either
// side of noon by half of it. season_swing comes from the seasons
// setting (settings.lua). DF's year begins in spring (Granite), so mid
// summer is 15 Malachite, day 126 counted from 0; the time of year is
// read from the clock's day, whatever the cycle's length.
//
// THE SKY: the clock is cur_year * 403200 + cur_year_tick (1200 ticks a
// day). The cycle is cycle_ticks long; dawn is centred a quarter of the
// way in, dusk three quarters, each dusk_ticks wide on a smoothstep, so
// the light glides and never steps more than one colour level at a time.
// Worked out every frame from the clock, never kept between rebuilds.
// The sky is one colour over the whole map, so nothing can jitter tile by
// tile with the weather.
//   NIGHT: between the new moon's colour (night_rgb: dark, barely blue)
//     and the full moon's (full_rgb: brighter and bluer), by THE MOON's
//     fullness, which cloud hides.
//   DAY: white, dimmed under cloud by the clouds setting, a touch cooler.
//   BETWEEN: the two mixed by the daylight, then TWILIGHT's tint.
// THE MOON: DF's full moons fall on fixed dates, 13 a year (Dwarf Fortress
//   Wiki, Season: 25 Granite, 23 Slate ... 2 and 28 Obsidian), about every
//   336 / 13 days. Fullness is a cosine over that period with its peak on
//   day 24 of the year (25 Granite, counted from 0). Derived from the
//   wiki's table, not read from the exe: DF's own moon icon is the check.
// CLOUDS: Lua reads the clouds over the fort's world tile and how much of
//   the 5 x 5 weather grid round the fort is raining or snowing (as
//   Detailed Weather's precipitation.lua reads them), once an in-game
//   hour, as a cover of 0 to 1 (cover_target), averaged over the world
//   tiles round the fort so a front passing over reads as a slow rise. The
//   cover used eases towards it by game time on an exponential, COVER_TAU_TICKS
//   to go about two thirds of the way (stage 4C's one-hour linear ease
//   strobed: an hour is half a second of play), so the light drifts over
//   game days, and holds still while paused.
// TWILIGHT: through dawn and dusk the light passes through a spectrum, by
//   the daylight: violet as the sky first lightens, rose, orange, gold,
//   then white (TWILIGHT_STOPS), as strong as the sunset setting says,
//   and muted under cloud (an overcast dawn is grey). Stage 4B's single
//   warming read well; this spreads it into the colours a dawn goes
//   through.
//
// TORCHES (stage 5): Lua lists every finished torch stand (lights.lua) in
// the block's light list. Each light has a FIELD: for every tile within
// torch_radius on its own level, how much of its light reaches it (0 to
// 255), worked out once and kept:
//   * falloff: 1 - d / (radius + 0.5), d the distance between tile
//     centres, so it fades to nothing at the radius and the radius is what
//     shows (stage 5's squared falloff left the outer third near nothing:
//     at radius 12, 4% at 10 tiles); the screen blend below keeps the
//     edge soft;
//   * walls: a tile is lit only if the straight line from the torch to it
//     (Bresenham) crosses no blocking tile on the way (tt_block: basic
//     shape Wall), so light doesn't leak through rock; the wall itself, as
//     the end of the line, is lit, so walls round a room show their face.
// A field is made again when the light list changes, and each one again
// every FIELD_REFRESH plans in turn, so a wall dug or built is seen within
// about a second. A screen cell takes a light's field when the tile shown
// there (the walk's tile, THE PLAN) is on the light's level, so a torch on
// a level seen below through open air lights it there too.
// Light from several torches adds; where the sum passes 255 it is scaled
// down by its brightest channel, keeping its colour (stage 6B: clipping
// each channel at 255 turned crowded fires white). The sum is laid over
// the darkness by a screen blend:
//     lit = 255 - (255 - dark) * (255 - light) / 255
// which never passes full brightness, keeps the torch's warm colour near
// it, and does nothing by day (the dark is already white).
//
// FIRES (stage 6): lights.lua adds DF's fires (world.event.fires: burning
// grass, trees, items) and campfires to the same list, after the torch
// stands (KIND_*). They are lit exactly as torches are, fields and all,
// with their own radius and colour (fire_radius, fire_rgb). A field is
// kept while its light's place stays. Stage 6C: lights.lua keeps every
// light in the same slot of the list for as long as it lasts (kind 0 an
// empty slot), so a spreading fire remakes only the new fires' fields;
// in stage 6 a burnt-out fire shifted every later one down a slot and
// their fields were all remade.
//
// GLOWS (stage 6B): lights.lua adds glowing plants (KIND_GLOW): a living
// plant whose raw's PREFSTRING mentions a glow, or whose ID is on its
// extra list, out of sight of the sky. Each carries its own colour (the
// raw's shrub or tree colour, at the glow_strength setting) in the kind's
// upper 24 bits, and reaches glow_radius tiles (dim and short, so caverns
// stay dark between them). A tree glows at its base, its top level and
// the level above (stage 6D: a mushroom's cap is a ring of TreeCapWall
// tiles, shape Wall, with its walkable surface, TreeCapFloor, a level up,
// so a light at the top level alone was boxed in and lit nothing seen).
// glow_gain (stage 6D) scales every glow, 100 as sent, up to 300.
//
// MAGMA (stage 6): every cell whose walk stops on magma (liquid with the
// designation's liquid_type bit, magma_mask) is a source. Magma comes in
// whole seas, so it gets no fields: each cell's distance to the nearest
// magma cell is found by two sweeps over the view (magma_glow), passing
// only between cells shown on the same level and never out of a wall, and
// the glow is 1 - d / (magma_radius + 0.5) of magma_rgb, added to the
// torches' and fires' light before the screen blend. Magma off the edge
// of the view casts nothing into it (at most magma_radius tiles of edge).
//
// FORCING (stage 5): Lua can pin the time of day, the moon or the cloud
// cover (force_phase, force_moon, force_cover; -1 off), so looks can be
// compared side by side and torches tested at night. The clock itself is
// never touched: only what the light is worked out from.
//
// THE TILE RECTANGLE, as DF's update_viewport_tile works it out (53.17,
// RVA 0x8f8fa0, non-cinematic path; matches g_src renderer_2d.hpp):
//     x = (zoom * 32 * tile_x) / 128 + origin_x      w = zoom * 32 / 128
//     y = (zoom * 32 * tile_y) / 128 + origin_y      h = w
// zoom is the renderer's viewport_zoom_factor (128 is 1:1). Measured with
// torchlight-screen-probe.lua (2026-12-15): DFHack's field offsets match
// the exe's; zoom 64, 128, 256 gave 16, 32, 64 px tiles.
//
// THREADS: both hooks run on the main thread inside display(), one after
// the other. dfhooks_prerender runs on the game thread while the main
// thread waits for it (detailed_weather_dll.cpp: THE FRAME), so the plan
// is made between frames and never read mid-change.
//
// HOW IT TALKS TO LUA (as Detailed Weather does): one fixed block of
// memory (THE BLOCK), its address published in the environment variable
// TORCHLIGHT_BLOCK. native.lua writes the addresses, offsets, the
// tiletype table and the settings; the DLL writes its counters.
//
// SAFETY:
//   * slots 4 and 6 are patched only if both still hold code inside DF's
//     exe, and the vtable itself sits in the exe. If another mod has
//     patched either (dflight hooks these same two), this refuses and logs;
//   * the patch is made from the prerender call, while the main thread is
//     waiting, so DF can't be inside either function;
//   * every address from Lua is checked readable before the hooks go in,
//     and every size read from DF is checked before it is used;
//   * a file named torchlight_hook.disable in DF's folder stops it;
//   * both slots go back at shutdown, if they still hold this hook.
//
// BUILD (x64 Native Tools Command Prompt for VS 2022, in this folder):
//   cl /nologo /O2 /EHsc /MD /LD torchlight_dll.cpp /Fe:dfhooks_torchlight.dll
// INSTALL: copy dfhooks_torchlight.dll into DF's folder (beside the exe).
// It does nothing until native.lua turns it on.
// =====================================================================

#include <windows.h>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdarg>
#include <cstddef>
#include <cmath>

// =====================================================================
// CONSTANTS
// =====================================================================
static const uint32_t LAYOUT = 20;
static const size_t TILE_SLOT = 4;      // renderer::update_viewport_tile(vp, x, y)
static const size_t ALL_SLOT = 6;       // renderer::update_all(): the UI, last thing in display()
static const size_t RENDER_SLOT = 13;   // renderer::render (present), only checked, never patched
static const int32_t MOST_DIM = 4096;   // a viewport side larger than this is not trusted
static const int32_t MAX_CELLS = 1 << 16;   // screen cells lit, at most (120 x 68 at 1920 zoomed out)
static const int32_t MOST_BLOCKS = 1024;    // map blocks a side larger than this are not trusted
static const int32_t MOST_LEVELS = 4096;
static const int MOST_DEPTH = 8;        // levels below the view walked down through open tiles
static const int MOST_LOWER = 16;       // lower viewports looked at, at most
static const int TT_TABLE = 2048;       // tiletype numbers the open table covers
static const int MAX_LIGHTS = 32768;    // lights in the list, at most
static const int MOST_RADIUS = 20;      // a torch's or fire's radius, at most (tiles)
static const int MOST_GLOW = 12;        // magma's glow, at most (tiles)
static const int KIND_TORCH = 1, KIND_FIRE = 2, KIND_CAMPFIRE = 3, KIND_HELD_TORCH = 4, KIND_LANTERN = 5,
                 KIND_LAMPPOST = 6;
static const int KIND_MAT_BASE = 16, MAT_KINDS = 18;   // 16..25 plant_*, 26..33 metal_* (16 = wild trees)
                                        // in kind's low byte; material glows carry RGB in the upper 24 bits

// (DYED LANTERNS) a lantern or lamp post whose lantern is glazed with a dye
// carries the dye's hue (brightest channel 255) in the kind's upper 24 bits,
// sent by lights.lua; 0 there is a plain lantern. The dyed light keeps the
// lantern's own brightness: the hue scaled by the brightest channel of the
// lantern colour, which already holds the strength setting.
static inline uint32_t dyed_rgb(uint32_t kind_word, uint32_t base) {
    const uint32_t hue = kind_word >> 8;
    if (!hue) return base;
    const uint32_t br = (base >> 16) & 255, bg = (base >> 8) & 255, bb = base & 255;
    const uint32_t top = br > bg ? (br > bb ? br : bb) : (bg > bb ? bg : bb);
    const uint32_t hr = (hue >> 16) & 255, hg = (hue >> 8) & 255, hb = hue & 255;
    return ((hr * top / 255) << 16) | ((hg * top / 255) << 8) | (hb * top / 255);
}
static const int MOST_GLOW_RADIUS = 12; // a glowing plant's radius, at most (tiles)
static const double MIDSUMMER_DAY = 126.0;   // SEASONS: 15 Malachite, from 0 at 1 Granite
static const double DAYS_PER_YEAR = 336.0;
static const int FIELD_SIDE = 2 * MOST_RADIUS + 1;
static const int FIELD_REFRESH = 100;   // plans between two makings of the same light's field
static const int SDL_BLENDMODE_ADD = 0x2;   // dst = src + dst (src alpha 255): fallback bloom
static const int SDL_BLENDMODE_MUL = 0x8;   // SDL 2.0.12+: dst = src * dst (src alpha 255)
static const uint32_t ADD_HAZE_MAX = 60;    // additive haze ceiling out of 255 at haze_strength = 100
static const int64_t TICKS_PER_YEAR = 403200;

enum : uint8_t { CLS_SKY = 0, CLS_UNDER = 1, CLS_COVERED = 2 };
// TWILIGHT's spectrum: at each daylight, the tint at full strength (r, g, b
// as fractions); straight lines between.
struct Stop { double day, r, g, b; };
// Clear-sky sunrise (cold steel-blue / icy morning) vs clear-sky sunset (warm amber-orange).
static const Stop DAWN_STOPS[] = {
    {0.00, 1.00, 1.00, 1.00},   // night
    {0.15, 0.46, 0.62, 1.00},   // cold pre-dawn slate blue
    {0.35, 0.60, 0.74, 1.00},   // crisp icy dawn blue
    {0.55, 0.78, 0.84, 1.00},   // cool pale morning blue
    {0.80, 0.92, 0.94, 0.98},   // crisp morning light
    {1.00, 1.00, 1.00, 1.00},   // day
};
static const Stop DUSK_STOPS[] = {
    {0.00, 1.00, 1.00, 1.00},   // night
    {0.15, 0.84, 0.42, 0.88},   // deep dusk violet
    {0.35, 1.00, 0.42, 0.32},   // deep crimson-orange
    {0.55, 1.00, 0.52, 0.16},   // vivid sunset orange
    {0.80, 1.00, 0.78, 0.42},   // warm golden hour
    {1.00, 1.00, 1.00, 1.00},   // day
};
// Partly cloudy (cover = 0.5): rosy-pink sunrise and warm magenta-pink sunset.
static const Stop PINK_DAWN_STOPS[] = {
    {0.00, 1.00, 1.00, 1.00},
    {0.15, 0.74, 0.46, 1.00},
    {0.35, 0.96, 0.48, 0.86},
    {0.55, 1.00, 0.54, 0.78},
    {0.80, 1.00, 0.78, 0.88},
    {1.00, 1.00, 1.00, 1.00},
};
static const Stop PINK_DUSK_STOPS[] = {
    {0.00, 1.00, 1.00, 1.00},
    {0.15, 0.88, 0.38, 0.86},
    {0.35, 1.00, 0.38, 0.64},
    {0.55, 1.00, 0.46, 0.62},
    {0.80, 1.00, 0.72, 0.74},
    {1.00, 1.00, 1.00, 1.00},
};
// Overcast (cover = 1.0): cold indigo-purple sunrise and deep plum-violet sunset.
static const Stop PURPLE_DAWN_STOPS[] = {
    {0.00, 1.00, 1.00, 1.00},
    {0.15, 0.54, 0.38, 1.00},
    {0.35, 0.62, 0.36, 1.00},
    {0.55, 0.68, 0.44, 1.00},
    {0.80, 0.80, 0.68, 1.00},
    {1.00, 1.00, 1.00, 1.00},
};
static const Stop PURPLE_DUSK_STOPS[] = {
    {0.00, 1.00, 1.00, 1.00},
    {0.15, 0.70, 0.30, 0.96},
    {0.35, 0.78, 0.30, 0.94},
    {0.55, 0.82, 0.36, 0.92},
    {0.80, 0.88, 0.64, 0.96},
    {1.00, 1.00, 1.00, 1.00},
};
static const double MOON_PERIOD_DAYS = 336.0 / 13.0;
static const double MOON_FULL_DAY = 24.0;      // 25 Granite, counted from 0
static const double MOON_CLOUD_HIDES = 0.90;   // full cloud at clouds=100 hides this much of the moon
static const double TWILIGHT_CLOUD_MUTES = 0.15;   // overcast shifts hue to purple instead of greying out
static const double COVER_TAU_TICKS = 1200;    // a game day: the cover goes about 2/3 of the way to a new target

// =====================================================================
// THE BLOCK: shared with native.lua, byte for byte
// =====================================================================
// native.lua reads and writes these at the SAME offsets (its OFF table).
// Change one side, change the other, and raise LAYOUT so a mismatch
// refuses rather than misreads.
#pragma pack(push, 1)
struct Block {
    // ---- HEADER ----
    char     magic[8];          // 0    "TLHOOK01"
    uint32_t layout;            // 8    LAYOUT
    uint32_t enabled;           // 12   Lua: 1 while the lighting is drawn
    uint32_t install;           // 16   Lua: 1 asks for the renderer hooks
    uint32_t hooked;            // 20   DLL: 1 once both slots are patched
    uint32_t install_failed;    // 24   DLL: 1 if it refused (see the log)
    uint32_t change;            // 28   Lua: bumped whenever enabled changes
    uint32_t change_done;       // 32   DLL: the change it last took up
    uint32_t map_ready;         // 36   Lua: 1 while the map addresses below are good (a map is loaded)
    // ---- ADDRESSES AND OFFSETS, filled by Lua from DFHack's layout ----
    uint64_t renderer;          // 40   the renderer object (enabler.renderer)
    uint64_t main_viewport;     // 48   &gps.main_viewport (a pointer field: a zoom remakes the viewport)
    uint64_t lower_viewports;   // 56   &gps.lower_viewport[0] (an array of pointers)
    uint64_t force_full;        // 64   &gps.force_full_display_count (int16)
    uint64_t window_x;          // 72   &window_x (int32 globals: the view's map corner)
    uint64_t window_y;          // 80
    uint64_t window_z;          // 88
    uint64_t block_index;       // 96   &world.map.block_index (a pointer field)
    uint64_t x_count_block;     // 104  &world.map.x_count_block (int32)
    uint64_t y_count_block;     // 112
    uint64_t z_count_block;     // 120
    uint64_t cur_year;          // 128  &cur_year (int32)
    uint64_t cur_year_tick;     // 136  &cur_year_tick (int32)
    uint32_t off_origin_x;      // 144  renderer_2d fields (53.17: 0x170, 0x174, 0x184, 0x108)
    uint32_t off_origin_y;      // 148
    uint32_t off_zoom;          // 152  viewport_zoom_factor
    uint32_t off_sdl_renderer;  // 156
    uint32_t lower_count;       // 160  slots in gps.lower_viewport
    uint32_t off_flag;          // 164  graphic_viewportst offsets (0 is a real offset)
    uint32_t off_dim_x;         // 168
    uint32_t off_dim_y;         // 172
    uint32_t off_tiletype;      // 176  map_block.tiletype (uint16 [16][16], x major)
    uint32_t off_designation;   // 180  map_block.designation (uint32 [16][16], x major)
    uint32_t outside_mask;      // 184  tile_designation's outside bit
    uint32_t hidden_mask;       // 188  its hidden bit
    // ---- SETTINGS, written by Lua (settings.lua) whenever they change ----
    uint32_t night_rgb;         // 192  the sky at darkest night, 0xRRGGBB
    uint32_t under_rgb;         // 196  indoors and underground, 0xRRGGBB
    uint32_t cycle_ticks;       // 200  ticks in one day and night (1200: one game day)
    uint32_t dusk_ticks;        // 204  ticks each of dawn and dusk takes
    // ---- THE SKY NOW, written by the DLL every frame ----
    int64_t  clock;             // 208  cur_year * 403200 + cur_year_tick
    uint32_t daylight_milli;    // 216  0 (night) to 1000 (day)
    uint32_t sky_rgb;           // 220  the sky's colour this frame
    // ---- COUNTERS, written by the DLL ----
    int64_t  prerender_calls;   // 224
    int64_t  plans;             // 232  frames planned
    int64_t  frames;            // 240  slot 6 calls
    int64_t  frames_lit;        // 248  frames with something lit
    int64_t  df_cells;          // 256  main viewport cells DF drew, summed
    int64_t  own_cells;         // 264  cells redrawn here for a change of light, summed
    int64_t  full_frames;       // 272  frames where DF drew every cell of the view
    int64_t  unplanned;         // 280  frames DF drew tiles that couldn't be lit (UNLIT FRAMES)
    int64_t  full_redraws;      // 288  full redraws asked for (lighting on or off)
    double   plan_us_total;     // 296
    double   plan_us_max;       // 304
    double   draw_us_total;     // 312  slot 6 work: redraws and the light pass
    double   draw_us_max;       // 320
    uint32_t screen_cells;      // 328  cells in the view at the last plan
    uint32_t df_cells_last;     // 332  cells DF drew in the last frame
    uint32_t own_cells_last;    // 336  cells redrawn here in the last frame
    uint32_t sky_cells_last;    // 340  cells the last plan found open to the sky
    int32_t  tile_px_last;      // 344
    uint32_t sdl_ok;            // 348  DLL: 1 when SDL2.dll's functions were found
    char     renderer_class[64];// 352
    // ---- TABLE, filled by Lua ----
    uint8_t  tt_open[TT_TABLE]; // 416  1: shape EMPTY or RAMP_TOP, the level below shows through
    // ---- LAYOUT 3 ----
    uint32_t subterranean_mask; // 2464 Lua: tile_designation's subterranean bit
    uint32_t flow_mask;         // 2468 Lua: its flow_size bits (water or magma depth)
    uint32_t sunset_milli;      // 2472 Lua: how warm twilight gets, 0 to 1000 (TWILIGHT)
    uint32_t covered_cells_last;// 2476 DLL: cells the last plan found COVERED
    // THE CELL PROBE: Lua asks about one map column (query_x, query_y, at
    // the view's level) by bumping query_serial; the next plan walks it and
    // writes what it found, then sets query_done to query_serial.
    int32_t  query_x;           // 2480
    int32_t  query_y;           // 2484
    uint32_t query_serial;      // 2488
    uint32_t query_done;        // 2492
    int32_t  q_z;               // 2496 the level the walk stopped at
    uint32_t q_depth;           // 2500 levels below the view
    uint32_t q_tt;              // 2504 that tile's tiletype
    uint32_t q_des;             // 2508 its designation word
    uint32_t q_class;           // 2512 CLS_*
    uint32_t q_why;             // 2516 1 solid, 2 liquid, 3 hidden, 4 no block, 5 walk limit
    // ---- LAYOUT 4 ----
    uint32_t full_rgb;          // 2520 Lua: the sky at night under a full moon, 0xRRGGBB
    uint32_t clouds_milli;      // 2524 Lua: how much full cloud dims the day, 0 to 1000
    uint32_t cover_target;      // 2528 Lua: the cloud cover over the fort, 0 to 1000 (CLOUDS)
    uint32_t cover_now;         // 2532 DLL: the cover used this frame, eased towards the target
    uint32_t moon_milli;        // 2536 DLL: the moon's fullness, 0 new to 1000 full
    uint32_t pad7;              // 2540
    // ---- LAYOUT 5 ----
    int32_t  force_phase;       // 2544 Lua: -1, or the time of day pinned, 0 (midnight) to 999 (FORCING)
    int32_t  force_moon;        // 2548 Lua: -1, or the moon pinned, 0 new to 1000 full
    int32_t  force_cover;       // 2552 Lua: -1, or the cloud cover pinned, 0 to 1000
    uint32_t torch_radius;      // 2556 Lua: tiles a torch's light reaches (TORCHES)
    uint32_t torch_rgb;         // 2560 Lua: a torch's light at its brightest, 0xRRGGBB
    uint32_t light_count;       // 2564 Lua: lights in the list below
    uint32_t light_serial;      // 2568 Lua: bumped whenever the list changes
    uint32_t lights_in_view;    // 2572 DLL: lights the last plan used
    uint32_t lit_cells_last;    // 2576 DLL: cells a light reached in the last plan
    uint32_t fields_made;       // 2580 DLL: fields made, summed
    double   light_us_total;    // 2584 DLL: the plan's light work, summed
    double   light_us_max;      // 2592
    uint8_t  tt_block[TT_TABLE];// 2600 Lua: 1 where a tile stops light (basic shape Wall)
    struct Light { int32_t x, y, z; uint32_t kind; } lights[MAX_LIGHTS];   // 4648 (KIND_*: torch stand, fire, campfire)
    // ---- LAYOUT 19 (lights[32768] = 524288 bytes from 4648 -> 528936) ----
    uint32_t season_swing;      // 528936 Lua: SEASONS, the day's share swings this much each way, in thousandths
    uint32_t sunrise_at;        // 528940 DLL: today's sunrise, thousandths of the cycle from midnight
    uint32_t sunset_at;         // 528944 DLL: today's sunset
    uint32_t pad8;              // 528948
    uint32_t magma_mask;        // 528952 Lua: the designation's liquid_type bit (set: magma)
    uint32_t magma_radius;      // 528956 Lua: tiles magma's glow reaches (MAGMA), 0 none
    uint32_t magma_rgb;         // 528960 Lua: magma's light at its brightest, 0xRRGGBB
    uint32_t fire_radius;       // 528964 Lua: tiles a fire's light reaches (FIRES)
    uint32_t fire_rgb;          // 528968 Lua: a fire's light at its brightest
    uint32_t magma_cells_last;  // 528972 DLL: cells showing magma in the last plan
    uint32_t glow_cells_last;   // 528976 DLL: cells magma's glow reached in the last plan
    uint32_t held_torch_radius; // 528980 Lua: equipped off-hand torch (0 none)
    uint32_t held_torch_rgb;    // 528984
    uint32_t lantern_radius;    // 528988 Lua: worn belt lantern (0 none)
    uint32_t lantern_rgb;       // 528992
    uint32_t campfire_radius;   // 528996 Lua: campfire radius (0 none)
    uint32_t campfire_rgb;      // 529000 Lua: campfire light at its brightest (torch hue)
    uint32_t mat_radius[MAT_KINDS]; // 529004 Lua: 0..9 plant_*, 10..17 metal_*
    uint32_t mat_gain[MAT_KINDS];   // 529076 Lua: strength 0..300 for each
    uint32_t bloom_strength;    // 529148 Lua: 0..100 overbright vibrancy dst*(1+src)
    uint32_t haze_strength;     // 529152 Lua: 0..100 additive atmospheric haze dst+src
    uint32_t bloom_custom_ok;   // 529156 DLL: 0 unchecked, 1 supported, 2 unsupported
    uint32_t off_occupancy;     // 529160 Lua: map_block.occupancy (uint32 [16][16], x major)
    uint32_t occ_bldg_mask;     // 529164 Lua: tile_occupancy.building bitmask
    uint32_t occ_bldg_shift;    // 529168 Lua: tile_occupancy.building bit shift
    // ---- LAYOUT 20 ----
    uint32_t lamppost_radius;   // 529172 Lua: built lamppost radius (0 none)
    uint32_t lamppost_rgb;      // 529176 Lua: built lamppost light at its brightest (lantern hue)
    uint32_t pad20;             // 529180
};                              // 529184 bytes
#pragma pack(pop)

static_assert(offsetof(Block, map_ready) == 36, "Block layout");
static_assert(offsetof(Block, renderer) == 40, "Block layout");
static_assert(offsetof(Block, cur_year_tick) == 136, "Block layout");
static_assert(offsetof(Block, off_origin_x) == 144, "Block layout");
static_assert(offsetof(Block, hidden_mask) == 188, "Block layout");
static_assert(offsetof(Block, night_rgb) == 192, "Block layout");
static_assert(offsetof(Block, clock) == 208, "Block layout");
static_assert(offsetof(Block, prerender_calls) == 224, "Block layout");
static_assert(offsetof(Block, plan_us_total) == 296, "Block layout");
static_assert(offsetof(Block, screen_cells) == 328, "Block layout");
static_assert(offsetof(Block, renderer_class) == 352, "Block layout");
static_assert(offsetof(Block, tt_open) == 416, "Block layout");
static_assert(offsetof(Block, subterranean_mask) == 2464, "Block layout");
static_assert(offsetof(Block, query_x) == 2480, "Block layout");
static_assert(offsetof(Block, full_rgb) == 2520, "Block layout");
static_assert(offsetof(Block, force_phase) == 2544, "Block layout");
static_assert(offsetof(Block, light_us_total) == 2584, "Block layout");
static_assert(offsetof(Block, tt_block) == 2600, "Block layout");
static_assert(offsetof(Block, lights) == 4648, "Block layout");
static_assert(offsetof(Block, season_swing) == 528936, "Block layout");
static_assert(offsetof(Block, magma_mask) == 528952, "Block layout");
static_assert(offsetof(Block, held_torch_radius) == 528980, "Block layout");
static_assert(offsetof(Block, mat_radius) == 529004, "Block layout");
static_assert(offsetof(Block, mat_gain) == 529076, "Block layout");
static_assert(offsetof(Block, bloom_strength) == 529148, "Block layout");
static_assert(offsetof(Block, off_occupancy) == 529160, "Block layout");
static_assert(offsetof(Block, lamppost_radius) == 529172, "Block layout");
static_assert(sizeof(Block) == 529184, "Block layout");

static Block g_block;   // zeroed at load: nothing happens until Lua fills it
static Block& B = g_block;

// =====================================================================
// STATE
// =====================================================================
// x64: a member call passes `this` in rcx, then the arguments, so these
// plain function types match DF's virtual methods.
typedef void (*tile_fn)(void* self, void* vp, int32_t x, int32_t y);
typedef void (*all_fn)(void* self);
static tile_fn  g_tile_original = nullptr;
static all_fn   g_all_original = nullptr;
static void**   g_tile_slot = nullptr;   // the vtable slots patched
static void**   g_all_slot = nullptr;
static uintptr_t g_base = 0;             // DF's exe, as loaded
static FILE*    g_log = nullptr;
static double   g_us_per_tick = 0;
static bool     g_disabled = false;
static bool     g_draw_on = false;       // copied from the block in the prerender call

// ---- THE PLAN (written on the game thread, read on the main thread) ----
// The view it was made for, each cell's colour, and each corner's: corner
// (cx, cy) is the top left of cell (cx, cy), at cx * (dy + 1) + cy.
static bool      g_plan_ready = false;
static int32_t   g_dx = 0, g_dy = 0;     // the main viewport's size the plan is for
static uint8_t*  g_cls = nullptr;        // a class a cell (CLS_*), at sx * dy + sy, as DF indexes
static int32_t*  g_cell_z = nullptr;     // the level of the tile shown in each cell (the walk's)
static uint8_t*  g_cell_tile = nullptr;  // MAGMA: what the shown tile is (TILE_* bits)
static uint8_t*  g_glow = nullptr;       // MAGMA: each cell's distance to magma, in eighths of a tile (255: none near)
static uint16_t* g_light = nullptr;      // TORCHES: light reaching each cell, 3 channels a cell (0 to 255 each)
static uint32_t* g_cell_rgb = nullptr;   // a colour a cell
static uint32_t* g_corner = nullptr;     // a colour a corner, 0xFFRRGGBB
static uint32_t* g_add_rgb = nullptr;    // additive bloom a cell, 0x00RRGGBB
static uint32_t* g_add_corner = nullptr; // additive bloom a corner, 0x00RRGGBB
// ---- WHAT EACH CELL WAS LAST LIT WITH (main thread) ----
// Its four corners as drawn, TL TR BL BR; 0 means not lit yet (any real
// corner has 0xFF in the top byte). Remade, all 0, when the view's size
// changes: every cell is then redrawn here once.
static uint32_t* g_drawn = nullptr;
static uint32_t* g_drawn_add = nullptr;
static uint8_t*  g_mark = nullptr;       // 1: DF drew the cell this frame
static int32_t   g_alloc_cells = 0;      // cells the arrays above hold
static int32_t*  g_list = nullptr;       // this frame's cells to light, DF's then ours
static int32_t   g_list_n = 0;
static int32_t   g_df_n = 0;             // of them, DF's
static bool      g_missed = false;       // DF drew main tiles this frame that can't be lit (UNLIT FRAMES)

// ---- SDL2.dll, found at start (DF links it; no import here) ----
struct Vertex { float x, y; uint8_t r, g, b, a; float u, v; };   // SDL_Vertex's layout (20 bytes)
static_assert(sizeof(Vertex) == 20, "SDL_Vertex layout");
typedef int (*sdl_set_blend_fn)(void* r, int mode);
typedef int (*sdl_get_blend_fn)(void* r, int* mode);
typedef int (*sdl_geometry_fn)(void* r, void* tex, const Vertex* v, int nv, const int* idx, int ni);
typedef int (*sdl_compose_blend_fn)(int sc, int dc, int co, int sa, int da, int ao);
static sdl_set_blend_fn SDL_SetRenderDrawBlendMode_ = nullptr;
static sdl_get_blend_fn SDL_GetRenderDrawBlendMode_ = nullptr;
static sdl_geometry_fn  SDL_RenderGeometry_ = nullptr;
static int      g_overbright_mode = 0;
static uint32_t g_overbright_state = 0;      // 0 unchecked, 1 supported, 2 unsupported
static uint32_t g_drawn_bloom_s = 0xFFFFFFFF, g_drawn_haze_s = 0xFFFFFFFF;
static Vertex g_verts[MAX_CELLS * 4];
static int    g_idx[MAX_CELLS * 6];     // two triangles a cell, the same pattern for every cell

// =====================================================================
// LOGGING, MEMORY CHECKS, TIMING
// =====================================================================
static void log_line(const char* fmt, ...) {
    if (!g_log) return;
    va_list ap;
    va_start(ap, fmt);
    vfprintf(g_log, fmt, ap);
    va_end(ap);
    fputc('\n', g_log);
    fflush(g_log);
}

// Is [p, p + n) committed, readable memory in one region? Every address
// from Lua is checked this way before the hooks go in.
static bool readable(const void* p, size_t n) {
    MEMORY_BASIC_INFORMATION m;
    if (!p || VirtualQuery(p, &m, sizeof m) != sizeof m) return false;
    if (m.State != MEM_COMMIT) return false;
    if (m.Protect & (PAGE_NOACCESS | PAGE_GUARD)) return false;
    uintptr_t end = (uintptr_t)m.BaseAddress + m.RegionSize;
    return (uintptr_t)p + n <= end;
}

static bool in_exe(const void* p) {
    MEMORY_BASIC_INFORMATION m;
    if (!p || VirtualQuery(p, &m, sizeof m) != sizeof m) return false;
    return m.State == MEM_COMMIT && (uintptr_t)m.AllocationBase == g_base;
}

// Is p code inside DF's exe? A slot that fails this has been patched by
// someone else (another DLL's code lives outside the exe).
static bool is_code(const void* p) {
    MEMORY_BASIC_INFORMATION m;
    if (!p || VirtualQuery(p, &m, sizeof m) != sizeof m) return false;
    if (m.State != MEM_COMMIT || (uintptr_t)m.AllocationBase != g_base) return false;
    return (m.Protect & (PAGE_EXECUTE | PAGE_EXECUTE_READ | PAGE_EXECUTE_READWRITE |
                         PAGE_EXECUTE_WRITECOPY)) != 0;
}

// The renderer's class name (MSVC x64 RTTI), for the record.
static void read_class_name(void** vt) {
    memcpy(B.renderer_class, "(unread)", 9);
    if (!readable(vt - 1, 8)) return;
    const uint32_t* col = (const uint32_t*)vt[-1];
    if (!readable(col, 24) || col[0] != 1) return;
    const char* name = (const char*)(g_base + col[3] + 16);
    if (!readable(name, sizeof B.renderer_class)) return;
    size_t i = 0;
    for (; i + 1 < sizeof B.renderer_class && name[i]; i++) B.renderer_class[i] = name[i];
    B.renderer_class[i] = 0;
}

static double ticks_now() {
    LARGE_INTEGER t;
    QueryPerformanceCounter(&t);
    return (double)t.QuadPart;
}

static bool find_sdl() {
    HMODULE sdl = GetModuleHandleA("SDL2.dll");
    if (!sdl) return false;
    SDL_SetRenderDrawBlendMode_ = (sdl_set_blend_fn)(void*)GetProcAddress(sdl, "SDL_SetRenderDrawBlendMode");
    SDL_GetRenderDrawBlendMode_ = (sdl_get_blend_fn)(void*)GetProcAddress(sdl, "SDL_GetRenderDrawBlendMode");
    SDL_RenderGeometry_ = (sdl_geometry_fn)(void*)GetProcAddress(sdl, "SDL_RenderGeometry");
    sdl_compose_blend_fn compose = (sdl_compose_blend_fn)(void*)GetProcAddress(sdl, "SDL_ComposeCustomBlendMode");
    if (compose) {
        // dstRGB = dstRGB * (1 + srcRGB), dstA = dstA (DST_COLOR=7, ONE=2, ZERO=1, OP_ADD=1)
        g_overbright_mode = compose(0x7, 0x2, 0x1, 0x1, 0x2, 0x1);
    } else {
        g_overbright_state = 2;
        B.bloom_custom_ok = 2;
    }
    for (int k = 0; k < MAX_CELLS; k++) {
        int* p = g_idx + k * 6;
        const int v = k * 4;   // vertices TL, TR, BL, BR
        p[0] = v; p[1] = v + 1; p[2] = v + 2;
        p[3] = v + 1; p[4] = v + 3; p[5] = v + 2;
    }
    return SDL_SetRenderDrawBlendMode_ && SDL_GetRenderDrawBlendMode_ && SDL_RenderGeometry_;
}

// =====================================================================
// READING DF'S DATA
// =====================================================================
static inline uint8_t* main_viewport() { return *(uint8_t* const*)(uintptr_t)B.main_viewport; }
static inline bool vp_active(const uint8_t* vp) { return vp && (*(const uint32_t*)(vp + B.off_flag) & 1); }
static inline int32_t vp_dx(const uint8_t* vp) { return *(const int32_t*)(vp + B.off_dim_x); }
static inline int32_t vp_dy(const uint8_t* vp) { return *(const int32_t*)(vp + B.off_dim_y); }

// The map: world.map.block_index is three arrays of pointers, [block x]
// [block y][z] (df.world.xml), each block 16 x 16 tiles of one level.
struct MapView { void* const* xs; int32_t bxn, byn, zn; };
static MapView g_map;

static bool read_map() {
    g_map.xs = *(void* const* const*)(uintptr_t)B.block_index;
    g_map.bxn = *(const int32_t*)(uintptr_t)B.x_count_block;
    g_map.byn = *(const int32_t*)(uintptr_t)B.y_count_block;
    g_map.zn = *(const int32_t*)(uintptr_t)B.z_count_block;
    return g_map.xs && g_map.bxn > 0 && g_map.byn > 0 && g_map.zn > 0 &&
           g_map.bxn <= MOST_BLOCKS && g_map.byn <= MOST_BLOCKS && g_map.zn <= MOST_LEVELS;
}

static inline const uint8_t* block_at(int32_t x, int32_t y, int32_t z) {
    if (x < 0 || y < 0 || z < 0 || (x >> 4) >= g_map.bxn || (y >> 4) >= g_map.byn || z >= g_map.zn) return nullptr;
    void* const* ys = (void* const*)g_map.xs[x >> 4];
    if (!ys) return nullptr;
    void* const* zs = (void* const*)ys[y >> 4];
    if (!zs) return nullptr;
    return (const uint8_t*)zs[z];
}
static inline int tile_of(int32_t x, int32_t y) { return ((x & 15) << 4) | (y & 15); }   // [x][y] in a block

// =====================================================================
// THE PLAN (game thread)
// =====================================================================
// THE SKY: 0 (night) to 1 (day) from the clock, on a smoothstep through
// dawn and dusk.
static double smoothstep(double t) {
    if (t <= 0) return 0;
    if (t >= 1) return 1;
    return t * t * (3 - 2 * t);
}
static double daylight_at(int64_t clock, bool* is_dawn = nullptr) {
    const double cycle = B.cycle_ticks ? (double)B.cycle_ticks : 1200.0;
    double w = (double)B.dusk_ticks / cycle;
    if (w < 1e-6) w = 1e-6;
    if (w > 0.45) w = 0.45;
    double phase = fmod((double)clock, cycle) / cycle;   // 0 to 1: midnight, dawn 0.25, noon 0.5, dusk 0.75
    if (B.force_phase >= 0) phase = (B.force_phase % 1000) / 1000.0;   // (FORCING)
    if (is_dawn) *is_dawn = (phase < 0.5);
    // SEASONS: the day's share of the cycle, by the time of year
    const double doy = fmod((double)(clock % TICKS_PER_YEAR) / 1200.0, DAYS_PER_YEAR);
    double share = 0.5 + (B.season_swing > 400 ? 400 : B.season_swing) / 1000.0 *
                         cos(2 * 3.14159265358979 * (doy - MIDSUMMER_DAY) / DAYS_PER_YEAR);
    const double rise = 0.5 - share / 2, set = 0.5 + share / 2;
    B.sunrise_at = (uint32_t)floor(rise * 1000 + 0.5);
    B.sunset_at = (uint32_t)floor(set * 1000 + 0.5);
    const double up = smoothstep((phase - (rise - w / 2)) / w);
    const double down = smoothstep((phase - (set - w / 2)) / w);
    return up * (1 - down);
}
static inline uint32_t mix_rgb(uint32_t a, uint32_t b, double t) {   // a towards b by t, each channel rounded
    uint32_t out = 0;
    for (int s = 0; s <= 16; s += 8) {
        const double ca = (double)((a >> s) & 255), cb = (double)((b >> s) & 255);
        out |= (uint32_t)floor(ca + (cb - ca) * t + 0.5) << s;
    }
    return out;
}

// A tile's class from its designation (THE PLAN, top).
static inline uint8_t class_of(uint32_t des) {
    if (des & B.outside_mask) return CLS_SKY;
    return (des & B.subterranean_mask) ? CLS_UNDER : CLS_COVERED;
}

// ---- CLOUDS: the cover eased towards Lua's target by game time ----
static double  g_cover = -1;        // -1: not yet known (taken as it is on the first plan)
static int64_t g_cover_clock = 0;
static double ease_cover(int64_t clock) {
    const double target = (B.cover_target > 1000 ? 1000 : B.cover_target) / 1000.0;
    const int64_t dt = clock - g_cover_clock;
    g_cover_clock = clock;
    if (g_cover < 0 || dt < 0 || dt > 20 * 1200) { g_cover = target; return g_cover; }   // (a start, a load, a jump)
    g_cover += (target - g_cover) * (1 - exp(-(double)dt / COVER_TAU_TICKS));
    return g_cover;
}

// ---- THE MOON: 0 new to 1 full ----
static double moon_fullness(int64_t clock) {
    const double days = (double)(clock % TICKS_PER_YEAR) / 1200.0;   // (13 periods a year exactly)
    return 0.5 + 0.5 * cos(2 * 3.14159265358979 * (days - MOON_FULL_DAY) / MOON_PERIOD_DAYS);
}

static void sample_stops(const Stop* stops, int n, double day, double out[3]) {
    out[0] = out[1] = out[2] = 1.0;
    for (int k = 0; k + 1 < n; k++) {
        const Stop& a = stops[k];
        const Stop& b = stops[k + 1];
        if (day < a.day || day > b.day) continue;
        const double f = (day - a.day) / (b.day - a.day);
        out[0] = a.r + (b.r - a.r) * f;
        out[1] = a.g + (b.g - a.g) * f;
        out[2] = a.b + (b.b - a.b) * f;
        break;
    }
}

// ---- THE SKY'S COLOUR (THE SKY, top) ----
// Also writes a twilight bloom wash into *twilight_add (0 at night, noon, or sunset=0).
static uint32_t sky_colour(double day, double cover, double moon, bool is_dawn, uint32_t* twilight_add = nullptr) {
    const double cscale = (B.clouds_milli > 1000 ? 1000 : B.clouds_milli) / 1000.0;
    // night: new moon towards full moon, then starlight/moonlight dimmed by overcast
    const uint32_t night = mix_rgb(B.night_rgb & 0xFFFFFF, B.full_rgb & 0xFFFFFF,
                                   moon * (1 - MOON_CLOUD_HIDES * cscale * cover));
    const double ndim = 1 - cscale * cover;
    const double nr = ((night >> 16) & 255) * ndim;
    const double ng = ((night >> 8) & 255) * ndim;
    const double nb = (night & 255) * ndim;
    // day: white dimmed by cloud (up to 80% at full overcast + clouds=100), a touch cooler under it
    const double dim = 1 - 0.80 * cscale * cover;
    const double dr = 255 * dim * (1 - 0.06 * cover), dg = 255 * dim * (1 - 0.03 * cover), db = 255 * dim;
    double ch[3];
    ch[0] = nr + (dr - nr) * day; ch[1] = ng + (dg - ng) * day; ch[2] = nb + (db - nb) * day;
    // twilight's spectrum: clear -> pink (partly cloudy) -> purple (overcast), cooler at dawn than dusk
    const double strength = (B.sunset_milli > 1000 ? 1000 : B.sunset_milli) / 1000.0 * (1 - TWILIGHT_CLOUD_MUTES * cover);
    const int n = (int)(sizeof DAWN_STOPS / sizeof DAWN_STOPS[0]);
    double tc[3], tp[3], tv[3], t[3];
    sample_stops(is_dawn ? DAWN_STOPS : DUSK_STOPS, n, day, tc);
    sample_stops(is_dawn ? PINK_DAWN_STOPS : PINK_DUSK_STOPS, n, day, tp);
    sample_stops(is_dawn ? PURPLE_DAWN_STOPS : PURPLE_DUSK_STOPS, n, day, tv);
    if (cover <= 0.5) {
        const double u = cover * 2.0;
        for (int c = 0; c < 3; c++) t[c] = tc[c] + (tp[c] - tc[c]) * u;
    } else {
        const double u = (cover - 0.5) * 2.0;
        for (int c = 0; c < 3; c++) t[c] = tp[c] + (tv[c] - tp[c]) * u;
    }
    uint32_t out = 0, tw_add = 0;
    const double env = 4.0 * day * (1.0 - day) * strength * (1.0 - 0.30 * cscale * cover);
    for (int c = 0; c < 3; c++) {
        double v = ch[c] * (1 - (1 - t[c]) * strength);
        v = v < 0 ? 0 : v > 255 ? 255 : v;
        out |= (uint32_t)floor(v + 0.5) << (8 * (2 - c));
        if (env > 0.01) {
            double a = t[c] * env * 110.0;
            if (a > 255.0) a = 255.0;
            tw_add |= (uint32_t)floor(a + 0.5) << (8 * (2 - c));
        }
    }
    if (twilight_add) *twilight_add = tw_add;
    return out;
}

// Each screen cell's class: the tile shown there, walking down through
// open tiles (the level below shows through), at most MOST_DEPTH levels;
// a tile holding liquid stops the walk (LIQUIDS). Off the map: SKY (DF
// shows nothing there). A hidden tile: UNDER (DF shows it black anyway).
// `q`, if given, gets what the walk found (THE CELL PROBE).
struct Walk { int32_t z; uint32_t depth, tt, des, why; };
static const uint8_t TILE_MAGMA = 1, TILE_WALL = 2, TILE_HIDDEN = 4;   // what a cell's shown tile is
static uint8_t cell_class(int32_t x, int32_t y, int32_t z, Walk* q = nullptr, int32_t* shown_z = nullptr,
                          uint8_t* shown_tile = nullptr) {
    Walk w = { z, 0, 0, 0, 0 };
    uint8_t c = CLS_UNDER;
    for (int d = 0; d <= MOST_DEPTH; d++, z--) {
        w.z = z; w.depth = (uint32_t)d;
        const uint8_t* blk = block_at(x, y, z);
        if (!blk) { c = d == 0 ? CLS_SKY : CLS_UNDER; w.why = 4; break; }
        const int t = tile_of(x, y);
        const uint32_t des = ((const uint32_t*)(blk + B.off_designation))[t];
        const uint16_t tt = ((const uint16_t*)(blk + B.off_tiletype))[t];
        w.tt = tt; w.des = des;
        if (des & B.hidden_mask) { c = CLS_UNDER; w.why = 3; break; }
        if (des & B.flow_mask) { c = class_of(des); w.why = 2; break; }
        if (B.off_occupancy && B.occ_bldg_mask) {
            const uint32_t occ = ((const uint32_t*)(blk + B.off_occupancy))[t];
            if (((occ & B.occ_bldg_mask) >> B.occ_bldg_shift) >= 2) { c = class_of(des); w.why = 1; break; }
        }
        const bool open = tt < TT_TABLE && B.tt_open[tt];
        if (!open) { c = class_of(des); w.why = 1; break; }
        if (d == MOST_DEPTH) { c = class_of(des); w.why = 5; break; }
    }
    if (q) *q = w;
    if (shown_z) *shown_z = w.z;
    if (shown_tile) {   // (MAGMA) the walk stopped on liquid: magma if the liquid_type bit is set
        uint8_t t = 0;
        if (w.why == 2 && (w.des & B.magma_mask)) t |= TILE_MAGMA;
        if (w.why == 1 && w.tt < (uint32_t)TT_TABLE && B.tt_block[w.tt]) t |= TILE_WALL;
        if (w.why == 3) t |= TILE_HIDDEN;
        *shown_tile = t;
    }
    return c;
}

// =====================================================================
// TORCHES (top): each light's field, kept, and the light each cell gets
// =====================================================================
struct Field { int32_t x, y, z, r; uint32_t made_plan; bool ok, glow; uint8_t f[FIELD_SIDE * FIELD_SIDE]; };
static Field*   g_fields = nullptr;        // one a light in the list, by its place in the list
static uint32_t g_fields_serial = 0xFFFFFFFF;
static uint32_t g_plan_count = 0;

// tt_block: 1 a wall, 2 a tree's or mushroom's own wall (trunk, cap).
// Both stop a torch's or fire's light (trunks cast shadows); a glow
// passes through tree walls (stage 6E: a glowing plant's light starts
// inside its own trunk or cap, and stage 6D's glows lit only the tile
// next to them), and only rock and built walls stop it.
static inline bool blocks_light(int32_t x, int32_t y, int32_t z, bool glow) {
    const uint8_t* blk = block_at(x, y, z);
    if (!blk) return true;
    const int t = tile_of(x, y);
    const uint16_t tt = ((const uint16_t*)(blk + B.off_tiletype))[t];
    const uint8_t b = tt < TT_TABLE ? B.tt_block[tt] : 0;
    if (glow ? b == 1 : b != 0) return true;
    const uint32_t des = ((const uint32_t*)(blk + B.off_designation))[t];
    if ((des & B.hidden_mask) && b != 2) return true;
    return false;
}

// True when a light sits in an unrevealed area. For a hidden tree/mushroom
// interior tile (e.g. TreeCapInterior inside a revealed cap), walk up to 3
// tiles cardinally stopping at rock walls to see if the cap itself is revealed.
static bool light_hidden(int32_t x, int32_t y, int32_t z, bool glow) {
    const uint8_t* blk = block_at(x, y, z);
    if (!blk) return true;
    const int t = tile_of(x, y);
    const uint32_t des = ((const uint32_t*)(blk + B.off_designation))[t];
    if (!(des & B.hidden_mask)) return false;
    if (!glow) return true;
    const uint16_t tt = ((const uint16_t*)(blk + B.off_tiletype))[t];
    if (tt >= TT_TABLE || B.tt_block[tt] != 2) return true;
    static const int32_t dirs[4][2] = { {1, 0}, {-1, 0}, {0, 1}, {0, -1} };
    for (int k = 0; k < 4; k++) {
        for (int d = 1; d <= 3; d++) {
            const uint8_t* nb = block_at(x + dirs[k][0] * d, y + dirs[k][1] * d, z);
            if (!nb) break;
            const int nt = tile_of(x + dirs[k][0] * d, y + dirs[k][1] * d);
            const uint16_t ntt = ((const uint16_t*)(nb + B.off_tiletype))[nt];
            const uint8_t b = ntt < TT_TABLE ? B.tt_block[nt] : 0;
            if (b == 1) break;
            const uint32_t nd = ((const uint32_t*)(nb + B.off_designation))[nt];
            if (!(nd & B.hidden_mask)) return false;
        }
    }
    return true;
}

// A light's field (TORCHES, top): falloff, and the straight line to each
// tile checked for a blocking tile before it.
static void make_field(Field& F, int32_t x, int32_t y, int32_t z, int32_t r, bool glow) {
    F.x = x; F.y = y; F.z = z; F.r = r; F.ok = true; F.glow = glow; F.made_plan = g_plan_count;
    memset(F.f, 0, sizeof F.f);
    const double reach = r + 0.5;
    for (int32_t ox = -r; ox <= r; ox++)
        for (int32_t oy = -r; oy <= r; oy++) {
            const double d = sqrt((double)(ox * ox + oy * oy));
            if (d >= reach) continue;
            // the line from the torch to the tile, Bresenham; the ends not checked
            int32_t cx = 0, cy = 0;
            const int32_t ax = ox < 0 ? -ox : ox, ay = oy < 0 ? -oy : oy;
            const int32_t sx = ox < 0 ? -1 : 1, sy = oy < 0 ? -1 : 1;
            int32_t err = ax - ay;
            bool clear = true;
            while (!(cx == ox && cy == oy)) {
                const int32_t e2 = 2 * err;
                if (e2 > -ay) { err -= ay; cx += sx; }
                if (e2 < ax) { err += ax; cy += sy; }
                if (cx == ox && cy == oy) break;
                if (blocks_light(x + cx, y + cy, z, glow)) { clear = false; break; }
            }
            if (!clear) continue;
            const double k = 1 - d / reach;
            F.f[(ox + MOST_RADIUS) * FIELD_SIDE + (oy + MOST_RADIUS)] = (uint8_t)floor(k * 255 + 0.5);
        }
    B.fields_made++;
}

// MAGMA (top): each cell's distance to the nearest cell showing magma, in
// eighths of a tile, by two sweeps over the view (a chamfer distance: 8 a
// step across, 11 a step diagonally, near enough 8 * sqrt 2). Light only
// passes between cells whose shown tiles are on the same level, and never
// out of a cell showing a wall: the wall's face glows, what is behind it
// doesn't. Returns the cells the glow reached (0: none to lay).
static uint32_t magma_glow(int32_t dx, int32_t dy) {
    const int32_t n = dx * dy;
    B.magma_cells_last = B.glow_cells_last = 0;
    if (!B.magma_mask || !B.magma_radius) return 0;
    const int32_t R = (int32_t)(B.magma_radius > (uint32_t)MOST_GLOW ? MOST_GLOW : B.magma_radius);
    const int32_t reach8 = 8 * R + 4;   // eighths: beyond this the glow is nothing
    uint32_t sources = 0;
    for (int32_t i = 0; i < n; i++) {
        const bool m = (g_cell_tile[i] & TILE_MAGMA) != 0;
        g_glow[i] = m ? 0 : 255;
        sources += m;
    }
    B.magma_cells_last = sources;
    if (!sources) return 0;
    // from neighbour j into cell i, costing `step`
    auto pull = [&](int32_t i, int32_t j, int32_t step) {
        if (g_glow[j] == 255 || (g_cell_tile[j] & TILE_WALL) || g_cell_z[j] != g_cell_z[i]) return;
        const int32_t d = g_glow[j] + step;
        if (d < g_glow[i] && d <= reach8) g_glow[i] = (uint8_t)d;
    };
    // forward: from the cells above and to the left (i = sx * dy + sy)
    for (int32_t sx = 0; sx < dx; sx++)
        for (int32_t sy = 0; sy < dy; sy++) {
            const int32_t i = sx * dy + sy;
            if (sy > 0) pull(i, i - 1, 8);
            if (sx > 0) {
                pull(i, i - dy, 8);
                if (sy > 0) pull(i, i - dy - 1, 11);
                if (sy < dy - 1) pull(i, i - dy + 1, 11);
            }
        }
    // backward: from the cells below and to the right
    for (int32_t sx = dx - 1; sx >= 0; sx--)
        for (int32_t sy = dy - 1; sy >= 0; sy--) {
            const int32_t i = sx * dy + sy;
            if (sy < dy - 1) pull(i, i + 1, 8);
            if (sx < dx - 1) {
                pull(i, i + dy, 8);
                if (sy < dy - 1) pull(i, i + dy + 1, 11);
                if (sy > 0) pull(i, i + dy - 1, 11);
            }
        }
    uint32_t reached = 0;
    for (int32_t i = 0; i < n; i++) reached += g_glow[i] != 255;
    B.glow_cells_last = reached;
    return reached;
}

// The light reaching each cell of the view from every torch near it, then
// laid over the cell's colour (the screen blend, TORCHES, top).
static void light_cells(int32_t wx, int32_t wy, int32_t wz, uint16_t z_present, int32_t dx, int32_t dy) {
    const double t0 = ticks_now();
    g_plan_count++;
    const int32_t n = dx * dy;
    memset(g_light, 0, (size_t)n * 3 * 2);
    memset(g_add_rgb, 0, (size_t)n * 4);
    uint32_t count = B.light_count < (uint32_t)MAX_LIGHTS ? B.light_count : MAX_LIGHTS;
    auto radius_of = [](uint32_t v) { int32_t r = (int32_t)v; return r < 1 ? 1 : r > MOST_RADIUS ? MOST_RADIUS : r; };
    auto mat_r = [](uint32_t v) { return v > (uint32_t)MOST_GLOW_RADIUS ? MOST_GLOW_RADIUS : (int32_t)v; };
    auto opt_r = [](uint32_t v) { return v > (uint32_t)MOST_RADIUS ? MOST_RADIUS : (int32_t)v; };
    const int32_t torch_r = radius_of(B.torch_radius), fire_r = radius_of(B.fire_radius);
    const int32_t held_torch_r = opt_r(B.held_torch_radius), lantern_r = opt_r(B.lantern_radius),
                  lamppost_r = opt_r(B.lamppost_radius), campfire_r = opt_r(B.campfire_radius);
    const uint32_t trgb = B.torch_rgb & 0xFFFFFF, frgb = B.fire_rgb & 0xFFFFFF,
                   htrgb = B.held_torch_rgb & 0xFFFFFF, lrgb = B.lantern_rgb & 0xFFFFFF,
                   lprgb = B.lamppost_rgb & 0xFFFFFF, crgb = B.campfire_rgb & 0xFFFFFF;

    // ---- MAGMA: its glow, from each cell's distance to magma ----
    const uint32_t glowing = magma_glow(dx, dy);
    if (glowing) {
        const int32_t R = (int32_t)(B.magma_radius > (uint32_t)MOST_GLOW ? MOST_GLOW : B.magma_radius);
        const double reach = R + 0.5;
        const uint32_t m = B.magma_rgb & 0xFFFFFF;
        const uint32_t mr = (m >> 16) & 255, mg = (m >> 8) & 255, mb = m & 255;
        for (int32_t i = 0; i < n; i++) {
            if (g_glow[i] == 255) continue;
            const double k = 1 - (g_glow[i] / 8.0) / reach;
            if (k <= 0) continue;
            uint16_t* c = g_light + (size_t)i * 3;
            c[0] = (uint16_t)(c[0] + mr * k); c[1] = (uint16_t)(c[1] + mg * k); c[2] = (uint16_t)(c[2] + mb * k);
        }
    }

    if (!g_fields) g_fields = (Field*)calloc(MAX_LIGHTS, sizeof(Field));
    // (a field is kept while its light's place, level and radius stay; walls
    // dug or built are caught by the refresh. Stage 5 also remade every
    // field whenever the list changed: with fires coming and going every
    // scan, that would have remade them all several times a second.)
    g_fields_serial = B.light_serial;
    uint32_t in_view = 0;
    for (uint32_t k = 0; g_fields && k < count; k++) {
        const Block::Light& L = B.lights[k];
        // (FIRES) a fire or campfire takes the fire's radius and colour, a torch stand the torch's;
        // (GLOWS) a glowing plant its own colour, sent in the kind's upper 24 bits
        const uint32_t kind = L.kind & 255;
        if (!kind) continue;   // (an empty slot: lights.lua keeps each light in its slot while it lasts)
        const int32_t dz = wz - L.z;
        if ((uint32_t)dz > (uint32_t)MOST_DEPTH || !(z_present & (1u << dz))) continue;
        const bool is_plant = kind == (uint32_t)KIND_MAT_BASE;
        int32_t r = 0; uint32_t rgb = 0, gain = 100;
        if (kind == (uint32_t)KIND_TORCH) { r = torch_r; rgb = trgb; }
        else if (kind == (uint32_t)KIND_FIRE) { r = fire_r; rgb = frgb; }
        else if (kind == (uint32_t)KIND_CAMPFIRE) { r = campfire_r; rgb = crgb; }
        else if (kind == (uint32_t)KIND_HELD_TORCH) { r = held_torch_r; rgb = htrgb; }
        else if (kind == (uint32_t)KIND_LANTERN) { r = lantern_r; rgb = dyed_rgb(L.kind, lrgb); }
        else if (kind == (uint32_t)KIND_LAMPPOST) { r = lamppost_r; rgb = dyed_rgb(L.kind, lprgb); }
        else if (kind >= (uint32_t)KIND_MAT_BASE && kind < (uint32_t)(KIND_MAT_BASE + MAT_KINDS)) {
            const uint32_t idx = kind - (uint32_t)KIND_MAT_BASE;
            r = mat_r(B.mat_radius[idx]);
            gain = B.mat_gain[idx];
            rgb = L.kind >> 8;
        }
        if (r <= 0 || gain == 0) continue;
        if (gain > 300) gain = 300;
        const uint32_t tr = ((rgb >> 16) & 255) * gain / 100, tg = ((rgb >> 8) & 255) * gain / 100,
                       tb = (rgb & 255) * gain / 100;
        if (L.x + r < wx || L.x - r >= wx + dx || L.y + r < wy || L.y - r >= wy + dy) continue;
        if (light_hidden(L.x, L.y, L.z, is_plant)) continue;
        Field& F = g_fields[k];
        if (!F.ok || F.x != L.x || F.y != L.y || F.z != L.z || F.r != r ||
            F.glow != is_plant ||
            (g_plan_count + k) % FIELD_REFRESH == 0)
            make_field(F, L.x, L.y, L.z, r, is_plant);
        in_view++;
        for (int32_t ox = -r; ox <= r; ox++) {
            const int32_t sx = L.x + ox - wx;
            if (sx < 0 || sx >= dx) continue;
            for (int32_t oy = -r; oy <= r; oy++) {
                const int32_t sy = L.y + oy - wy;
                if (sy < 0 || sy >= dy) continue;
                const uint8_t f = F.f[(ox + MOST_RADIUS) * FIELD_SIDE + (oy + MOST_RADIUS)];
                if (!f) continue;
                const int32_t i = sx * dy + sy;
                if (g_cell_z[i] != L.z) continue;   // (the tile shown here is on another level)
                uint16_t* c = g_light + (size_t)i * 3;
                // (summed with a ceiling, so a crowd of lights can't wrap the 16 bits)
                const uint32_t a = c[0] + tr * f / 255, b = c[1] + tg * f / 255, d = c[2] + tb * f / 255;
                c[0] = (uint16_t)(a > 65535 ? 65535 : a); c[1] = (uint16_t)(b > 65535 ? 65535 : b);
                c[2] = (uint16_t)(d > 65535 ? 65535 : d);
            }
        }
    }
    uint32_t lit = 0;
    for (int32_t i = 0; i < n; i++) {
        if (g_cell_tile[i] & TILE_HIDDEN) continue;
        const uint16_t* c = g_light + (size_t)i * 3;
        if (!c[0] && !c[1] && !c[2]) continue;
        const uint32_t base = g_cell_rgb[i];
        // (THE CAP) where lights crowd, the sum is scaled down by its
        // brightest channel rather than each channel clipped at 255: a
        // clipped sum whitens (red caps first, then green, then blue
        // catches up), so a wildfire read as daylight in stage 6.
        const uint32_t top = c[0] > c[1] ? (c[0] > c[2] ? c[0] : c[2]) : (c[1] > c[2] ? c[1] : c[2]);
        uint32_t out = 0, add = 0;
        const bool want_add = B.bloom_strength > 0 || B.haze_strength > 0;
        for (int ch = 0; ch < 3; ch++) {
            const uint32_t dark = (base >> (8 * (2 - ch))) & 255;
            const uint32_t light = top > 255 ? c[ch] * 255 / top : c[ch];
            out |= (255 - (255 - dark) * (255 - light) / 255) << (8 * (2 - ch));
            if (want_add) {
                const uint32_t a = light * (255 - dark) / 255;
                add |= (a > 255 ? 255 : a) << (8 * (2 - ch));
            }
        }
        g_cell_rgb[i] = out;
        g_add_rgb[i] = add;
        lit++;
    }
    B.lights_in_view = in_view;
    B.lit_cells_last = lit;
    const double us = (ticks_now() - t0) * g_us_per_tick;
    B.light_us_total += us;
    if (us > B.light_us_max) B.light_us_max = us;
}

// The arrays for a view of dx x dy cells: kept while the size stays, else
// remade with nothing lit yet. Called on the game thread while the main
// thread waits, so the hooks never see them half made.
static bool size_arrays(int32_t dx, int32_t dy) {
    if (dx == g_dx && dy == g_dy && g_cls) return true;
    const int32_t n = dx * dy, nc = (dx + 1) * (dy + 1);
    free(g_cls); free(g_cell_rgb); free(g_corner); free(g_add_rgb); free(g_add_corner);
    free(g_drawn); free(g_drawn_add); free(g_mark); free(g_list);
    free(g_cell_z); free(g_light); free(g_cell_tile); free(g_glow);
    g_cell_z = (int32_t*)calloc((size_t)n, 4);
    g_cell_tile = (uint8_t*)calloc((size_t)n, 1);
    g_glow = (uint8_t*)calloc((size_t)n, 1);
    g_light = (uint16_t*)calloc((size_t)n * 3, 2);
    g_cls = (uint8_t*)calloc((size_t)n, 1);
    g_cell_rgb = (uint32_t*)calloc((size_t)n, 4);
    g_corner = (uint32_t*)calloc((size_t)nc, 4);
    g_add_rgb = (uint32_t*)calloc((size_t)n, 4);
    g_add_corner = (uint32_t*)calloc((size_t)nc, 4);
    g_drawn = (uint32_t*)calloc((size_t)n * 4, 4);
    g_drawn_add = (uint32_t*)calloc((size_t)n * 4, 4);
    g_mark = (uint8_t*)calloc((size_t)n, 1);
    g_list = (int32_t*)calloc((size_t)n, 4);
    if (!g_cls || !g_cell_rgb || !g_corner || !g_add_rgb || !g_add_corner || !g_drawn || !g_drawn_add ||
        !g_mark || !g_list || !g_cell_z || !g_light || !g_cell_tile || !g_glow) {
        free(g_cls); free(g_cell_rgb); free(g_corner); free(g_add_rgb); free(g_add_corner);
        free(g_drawn); free(g_drawn_add); free(g_mark); free(g_list);
        free(g_cell_z); free(g_light); free(g_cell_tile); free(g_glow);
        g_cell_tile = g_glow = nullptr;
        g_cls = nullptr; g_cell_rgb = g_corner = g_add_rgb = g_add_corner = nullptr;
        g_drawn = g_drawn_add = nullptr; g_mark = nullptr; g_list = nullptr;
        g_cell_z = nullptr; g_light = nullptr;
        g_dx = g_dy = 0; g_alloc_cells = 0;
        return false;
    }
    g_dx = dx; g_dy = dy; g_alloc_cells = n;
    g_list_n = g_df_n = 0;
    return true;
}

static void plan() {
    g_plan_ready = false;
    if (!B.map_ready || !B.window_x || !B.block_index || !B.cur_year || !B.cur_year_tick) return;
    uint8_t* vp = main_viewport();
    if (!vp) return;
    const int32_t dx = vp_dx(vp), dy = vp_dy(vp);
    if (dx <= 0 || dy <= 0 || dx > MOST_DIM || dy > MOST_DIM || dx * dy > MAX_CELLS) return;
    if (!read_map()) return;
    const double t0 = ticks_now();
    if (!size_arrays(dx, dy)) return;

    // ---- THE SKY NOW ----
    const int64_t clock = (int64_t)*(const int32_t*)(uintptr_t)B.cur_year * TICKS_PER_YEAR +
                          *(const int32_t*)(uintptr_t)B.cur_year_tick;
    bool is_dawn = false;
    const double day = daylight_at(clock, &is_dawn);
    double cover = ease_cover(clock);
    double moon = moon_fullness(clock);
    if (B.force_cover >= 0) cover = (B.force_cover > 1000 ? 1000 : B.force_cover) / 1000.0;   // (FORCING)
    if (B.force_moon >= 0) moon = (B.force_moon > 1000 ? 1000 : B.force_moon) / 1000.0;
    uint32_t tw_add = 0;
    const uint32_t sky = sky_colour(day, cover, moon, is_dawn, &tw_add);
    const uint32_t under = B.under_rgb & 0xFFFFFF;
    B.cover_now = (uint32_t)floor(cover * 1000 + 0.5);
    B.moon_milli = (uint32_t)floor(moon * 1000 + 0.5);
    B.clock = clock;
    B.daylight_milli = (uint32_t)floor(day * 1000 + 0.5);
    B.sky_rgb = sky;

    // ---- EACH CELL ----
    const int32_t wx = *(const int32_t*)(uintptr_t)B.window_x;
    const int32_t wy = *(const int32_t*)(uintptr_t)B.window_y;
    const int32_t wz = *(const int32_t*)(uintptr_t)B.window_z;
    uint32_t sky_cells = 0, covered_cells = 0;
    uint16_t z_present = 0;
    for (int32_t sx = 0; sx < dx; sx++)
        for (int32_t sy = 0; sy < dy; sy++) {
            const int32_t i = sx * dy + sy;
            const uint8_t c = cell_class(wx + sx, wy + sy, wz, nullptr, &g_cell_z[i], &g_cell_tile[i]);
            g_cls[i] = c;
            g_cell_rgb[i] = c == CLS_UNDER ? under : sky;
            sky_cells += c == CLS_SKY;
            covered_cells += c == CLS_COVERED;
            const int32_t dz = wz - g_cell_z[i];
            if ((uint32_t)dz <= (uint32_t)MOST_DEPTH) z_present |= (uint16_t)(1u << dz);
        }

    // ---- MAGMA, FIRES AND TORCHES: their light laid over the darkness ----
    light_cells(wx, wy, wz, z_present, dx, dy);

    // ---- TWILIGHT ATMOSPHERE WASH (outdoor cells only, 0 at noon/night/sunset=0) ----
    if (tw_add && (B.bloom_strength > 0 || B.haze_strength > 0)) {
        const uint32_t tr = (tw_add >> 16) & 255, tg = (tw_add >> 8) & 255, tb = tw_add & 255;
        const int32_t total = dx * dy;
        for (int32_t i = 0; i < total; i++) {
            if (g_cls[i] == CLS_UNDER || (g_cell_tile[i] & TILE_HIDDEN)) continue;
            const uint32_t cur = g_add_rgb[i];
            uint32_t r = ((cur >> 16) & 255) + tr; if (r > 255) r = 255;
            uint32_t g = ((cur >> 8) & 255) + tg;  if (g > 255) g = 255;
            uint32_t b = (cur & 255) + tb;         if (b > 255) b = 255;
            g_add_rgb[i] = (r << 16) | (g << 8) | b;
        }
    }

    // ---- THE CELL PROBE ----
    if (B.query_serial != B.query_done) {
        Walk w;
        B.q_class = cell_class(B.query_x, B.query_y, wz, &w);
        B.q_z = w.z; B.q_depth = w.depth; B.q_tt = w.tt; B.q_des = w.des; B.q_why = w.why;
        B.query_done = B.query_serial;
    }

    // ---- EACH CORNER: the mean of the (up to four) cells round it ----
    for (int32_t cx = 0; cx <= dx; cx++)
        for (int32_t cy = 0; cy <= dy; cy++) {
            uint32_t r = 0, g = 0, b = 0, ar = 0, ag = 0, ab = 0, n = 0;
            for (int32_t ax = cx - 1; ax <= cx; ax++)
                for (int32_t ay = cy - 1; ay <= cy; ay++) {
                    if (ax < 0 || ay < 0 || ax >= dx || ay >= dy) continue;
                    const int32_t ci = ax * dy + ay;
                    const uint32_t c = g_cell_rgb[ci], a = g_add_rgb[ci];
                    r += (c >> 16) & 255; g += (c >> 8) & 255; b += c & 255;
                    ar += (a >> 16) & 255; ag += (a >> 8) & 255; ab += a & 255;
                    n++;
                }
            const int32_t ki = cx * (dy + 1) + cy;
            g_corner[ki] = 0xFF000000u | (((r + n / 2) / n) << 16) | (((g + n / 2) / n) << 8) | ((b + n / 2) / n);
            g_add_corner[ki] = (((ar + n / 2) / n) << 16) | (((ag + n / 2) / n) << 8) | ((ab + n / 2) / n);
        }

    const double us = (ticks_now() - t0) * g_us_per_tick;
    B.plans++;
    B.plan_us_total += us;
    if (us > B.plan_us_max) B.plan_us_max = us;
    B.screen_cells = (uint32_t)(dx * dy);
    B.sky_cells_last = sky_cells;
    B.covered_cells_last = covered_cells;
    g_plan_ready = true;
}

// =====================================================================
// THE HOOKS (main thread, inside display())
// =====================================================================
// SLOT 4: DF draws the tile first, exactly as before; then, if it is a
// main viewport tile, it is noted for this frame's light pass. Lower
// viewports (the levels seen below) are drawn into the same cell just
// before the main one, so the main tile's rectangle covers them.
static void tile_hook(void* self, void* vp, int32_t x, int32_t y) {
    g_tile_original(self, vp, x, y);
    if (!g_draw_on) return;
    if (vp != (void*)main_viewport()) return;
    const uint8_t* v = (const uint8_t*)vp;
    if (!g_plan_ready || vp_dx(v) != g_dx || vp_dy(v) != g_dy) { g_missed = true; return; }
    if ((uint32_t)x >= (uint32_t)g_dx || (uint32_t)y >= (uint32_t)g_dy) return;
    const int32_t i = x * g_dy + y;
    if (g_mark[i]) return;   // already noted this frame
    g_mark[i] = 1;
    g_list[g_list_n++] = i;
}

// The four corners a cell is lit with, TL TR BL BR.
static inline void corners_of(int32_t i, uint32_t out[4]) {
    if (g_cell_tile[i] & TILE_HIDDEN) {
        const uint32_t u = 0xFF000000u | (B.under_rgb & 0xFFFFFF);
        out[0] = out[1] = out[2] = out[3] = u;
        return;
    }
    const int32_t x = i / g_dy, y = i % g_dy, s = g_dy + 1;
    out[0] = g_corner[x * s + y];
    out[1] = g_corner[(x + 1) * s + y];
    out[2] = g_corner[x * s + y + 1];
    out[3] = g_corner[(x + 1) * s + y + 1];
}
static inline void add_corners_of(int32_t i, uint32_t out[4]) {
    if (g_cell_tile[i] & TILE_HIDDEN) { out[0] = out[1] = out[2] = out[3] = 0; return; }
    const int32_t x = i / g_dy, y = i % g_dy, s = g_dy + 1;
    out[0] = g_add_corner[x * s + y];
    out[1] = g_add_corner[(x + 1) * s + y];
    out[2] = g_add_corner[x * s + y + 1];
    out[3] = g_add_corner[(x + 1) * s + y + 1];
}

// SLOT 6: the cells whose light changed redrawn (A CHANGE OF LIGHT), then
// every cell drawn this frame multiplied by its light, then DF's own
// update_all draws the UI on top. SDL's blend mode is put back as it was.
static void all_hook(void* self) {
    B.frames++;
    if (g_draw_on && g_plan_ready && B.sdl_ok && !g_missed) {
        const double t0 = ticks_now();
        uint8_t* mvp = main_viewport();
        g_df_n = g_list_n;
        if (B.bloom_strength != g_drawn_bloom_s || B.haze_strength != g_drawn_haze_s) {
            g_drawn_bloom_s = B.bloom_strength;
            g_drawn_haze_s = B.haze_strength;
            if (g_drawn) memset(g_drawn, 0, (size_t)g_alloc_cells * 16);
            if (g_drawn_add) memset(g_drawn_add, 0, (size_t)g_alloc_cells * 16);
        }

        // ---- CELLS WHOSE LIGHT CHANGED, REDRAWN HERE ----
        if (vp_active(mvp) && vp_dx(mvp) == g_dx && vp_dy(mvp) == g_dy) {
            uint8_t* lower[MOST_LOWER];
            int nl = 0;
            const int count = B.lower_count < (uint32_t)MOST_LOWER ? (int)B.lower_count : MOST_LOWER;
            for (int k = count - 1; k >= 0; k--) {   // deepest first, as display() draws them
                uint8_t* lv = ((uint8_t* const*)(uintptr_t)B.lower_viewports)[k];
                if (vp_active(lv) && vp_dx(lv) == g_dx && vp_dy(lv) == g_dy) lower[nl++] = lv;
            }
            const int32_t n = g_dx * g_dy;
            uint32_t want[4], want_add[4];
            for (int32_t i = 0; i < n; i++) {
                if (g_mark[i]) continue;
                corners_of(i, want);
                add_corners_of(i, want_add);
                const uint32_t* had = g_drawn + (size_t)i * 4;
                const uint32_t* had_add = g_drawn_add + (size_t)i * 4;
                if (had[0] == want[0] && had[1] == want[1] && had[2] == want[2] && had[3] == want[3] &&
                    had_add[0] == want_add[0] && had_add[1] == want_add[1] &&
                    had_add[2] == want_add[2] && had_add[3] == want_add[3]) continue;
                const int32_t x = i / g_dy, y = i % g_dy;
                for (int k = 0; k < nl; k++) g_tile_original(self, lower[k], x, y);
                g_tile_original(self, mvp, x, y);
                g_mark[i] = 1;
                g_list[g_list_n++] = i;
            }
        }

        // ---- THE LIGHT PASS: every listed cell, one SDL call (+ additive bloom) ----
        if (g_list_n > 0) {
            const uint8_t* r = (const uint8_t*)self;
            const int32_t zoom = *(const int32_t*)(r + B.off_zoom);
            const int32_t ox = *(const int32_t*)(r + B.off_origin_x);
            const int32_t oy = *(const int32_t*)(r + B.off_origin_y);
            const int32_t px = zoom * 32 / 128;
            uint32_t c[4];
            for (int32_t k = 0; k < g_list_n; k++) {
                const int32_t i = g_list[k];
                const int32_t x = i / g_dy, y = i % g_dy;
                // (THE TILE RECTANGLE, top: the same arithmetic as DF's own)
                const float x0 = (float)((zoom * 32 * x) / 128 + ox), y0 = (float)((zoom * 32 * y) / 128 + oy);
                const float x1 = x0 + (float)px, y1 = y0 + (float)px;
                corners_of(i, c);
                memcpy(g_drawn + (size_t)i * 4, c, sizeof c);
                Vertex* v = g_verts + k * 4;
                const float xs[4] = {x0, x1, x0, x1}, ys[4] = {y0, y0, y1, y1};
                for (int q = 0; q < 4; q++) {
                    v[q].x = xs[q]; v[q].y = ys[q];
                    v[q].r = (uint8_t)(c[q] >> 16); v[q].g = (uint8_t)(c[q] >> 8); v[q].b = (uint8_t)c[q]; v[q].a = 255;
                    v[q].u = v[q].v = 0;
                }
            }
            void* sdl = *(void* const*)(r + B.off_sdl_renderer);
            if (sdl) {
                int old_mode = 0;
                SDL_GetRenderDrawBlendMode_(sdl, &old_mode);
                SDL_SetRenderDrawBlendMode_(sdl, SDL_BLENDMODE_MUL);
                SDL_RenderGeometry_(sdl, nullptr, g_verts, g_list_n * 4, g_idx, g_list_n * 6);
                const uint32_t bs = B.bloom_strength > 100 ? 100 : B.bloom_strength;
                bool use_overbright = false;
                if (bs > 0 && g_overbright_mode && g_overbright_state != 2) {
                    if (g_overbright_state == 0) {
                        if (SDL_SetRenderDrawBlendMode_(sdl, g_overbright_mode) == 0) {
                            g_overbright_state = 1;
                            B.bloom_custom_ok = 1;
                        } else {
                            g_overbright_state = 2;
                            B.bloom_custom_ok = 2;
                            log_line("custom bloom blend mode unsupported; falling back to SDL_BLENDMODE_ADD.");
                        }
                    }
                    use_overbright = (g_overbright_state == 1);
                }
                uint32_t eff_haze = B.haze_strength > 100 ? 100 : B.haze_strength;
                if (bs > 0 && !use_overbright && bs > eff_haze) eff_haze = bs;

                int32_t add_n = 0;
                for (int32_t k = 0; k < g_list_n; k++) {
                    const int32_t i = g_list[k];
                    add_corners_of(i, c);
                    memcpy(g_drawn_add + (size_t)i * 4, c, sizeof c);
                    if (!use_overbright || !(c[0] | c[1] | c[2] | c[3])) continue;
                    const int32_t x = i / g_dy, y = i % g_dy;
                    const float x0 = (float)((zoom * 32 * x) / 128 + ox), y0 = (float)((zoom * 32 * y) / 128 + oy);
                    const float x1 = x0 + (float)px, y1 = y0 + (float)px;
                    Vertex* v = g_verts + add_n * 4;
                    const float xs[4] = {x0, x1, x0, x1}, ys[4] = {y0, y0, y1, y1};
                    for (int q = 0; q < 4; q++) {
                        v[q].x = xs[q]; v[q].y = ys[q];
                        v[q].r = (uint8_t)(((c[q] >> 16) & 255) * bs / 100);
                        v[q].g = (uint8_t)(((c[q] >> 8) & 255) * bs / 100);
                        v[q].b = (uint8_t)((c[q] & 255) * bs / 100);
                        v[q].a = 255; v[q].u = v[q].v = 0;
                    }
                    add_n++;
                }
                if (add_n > 0) {
                    SDL_SetRenderDrawBlendMode_(sdl, g_overbright_mode);
                    SDL_RenderGeometry_(sdl, nullptr, g_verts, add_n * 4, g_idx, add_n * 6);
                }
                if (eff_haze > 0) {
                    int32_t haze_n = 0;
                    for (int32_t k = 0; k < g_list_n; k++) {
                        const int32_t i = g_list[k];
                        const uint32_t* hc = g_drawn_add + (size_t)i * 4;
                        if (!(hc[0] | hc[1] | hc[2] | hc[3])) continue;
                        const int32_t x = i / g_dy, y = i % g_dy;
                        const float x0 = (float)((zoom * 32 * x) / 128 + ox), y0 = (float)((zoom * 32 * y) / 128 + oy);
                        const float x1 = x0 + (float)px, y1 = y0 + (float)px;
                        Vertex* v = g_verts + haze_n * 4;
                        const float xs[4] = {x0, x1, x0, x1}, ys[4] = {y0, y0, y1, y1};
                        for (int q = 0; q < 4; q++) {
                            v[q].x = xs[q]; v[q].y = ys[q];
                            v[q].r = (uint8_t)(((hc[q] >> 16) & 255) * eff_haze * ADD_HAZE_MAX / 25500);
                            v[q].g = (uint8_t)(((hc[q] >> 8) & 255) * eff_haze * ADD_HAZE_MAX / 25500);
                            v[q].b = (uint8_t)((hc[q] & 255) * eff_haze * ADD_HAZE_MAX / 25500);
                            v[q].a = 255; v[q].u = v[q].v = 0;
                        }
                        haze_n++;
                    }
                    if (haze_n > 0) {
                        SDL_SetRenderDrawBlendMode_(sdl, SDL_BLENDMODE_ADD);
                        SDL_RenderGeometry_(sdl, nullptr, g_verts, haze_n * 4, g_idx, haze_n * 6);
                    }
                }
                SDL_SetRenderDrawBlendMode_(sdl, old_mode);
            }
            B.frames_lit++;
            B.tile_px_last = px;
        }
        B.df_cells += g_df_n;
        B.own_cells += g_list_n - g_df_n;
        B.df_cells_last = (uint32_t)g_df_n;
        B.own_cells_last = (uint32_t)(g_list_n - g_df_n);
        if (g_df_n == g_dx * g_dy) B.full_frames++;
        if (g_list_n > 0) {   // (timed over lit frames, as the average is taken over them)
            const double us = (ticks_now() - t0) * g_us_per_tick;
            B.draw_us_total += us;
            if (us > B.draw_us_max) B.draw_us_max = us;
        }
    } else if (g_missed) {
        // UNLIT FRAMES: DF drew main tiles with no plan to light them by (no
        // plan yet, or a view of another size than the plan's: it shouldn't
        // happen, the plan reads the view just before DF draws). Which tiles
        // isn't kept, so none counts as lit any more: the next lit frame
        // relights every cell, so none is left unlit while marked lit.
        if (g_drawn) memset(g_drawn, 0, (size_t)g_alloc_cells * 16);
        if (g_drawn_add) memset(g_drawn_add, 0, (size_t)g_alloc_cells * 16);
        B.unplanned++;
    }
    for (int32_t k = 0; k < g_list_n; k++) g_mark[g_list[k]] = 0;
    g_list_n = g_df_n = 0;
    g_missed = false;
    g_all_original(self);
}

// =====================================================================
// INSTALLING AND REMOVING THE HOOKS
// =====================================================================
static bool patch(void** slot, void* fn) {
    DWORD old;
    if (!VirtualProtect(slot, sizeof(void*), PAGE_READWRITE, &old)) return false;
    InterlockedExchangePointer(slot, fn);
    VirtualProtect(slot, sizeof(void*), old, &old);
    return true;
}

// Called only from the prerender call, while the main thread waits.
static bool install_hooks() {
    const uint64_t addrs[4] = {B.main_viewport, B.lower_viewports, B.window_x, B.cur_year};
    for (uint64_t a : addrs)
        if (!readable((const void*)(uintptr_t)a, 8)) { log_line("NOT HOOKING: an address from Lua is not readable."); return false; }
    if (!readable((const void*)(uintptr_t)B.force_full, 2)) {
        log_line("NOT HOOKING: force_full_display_count from Lua is not readable.");
        return false;
    }
    if (!B.off_dim_x || !B.off_dim_y || !B.off_tiletype || !B.off_designation || !B.outside_mask) {
        log_line("NOT HOOKING: offsets from Lua are missing.");
        return false;
    }
    uint8_t* obj = (uint8_t*)(uintptr_t)B.renderer;
    if (!readable(obj, 0x200)) { log_line("NOT HOOKING: the renderer address from Lua is not readable."); return false; }
    const uint32_t offs[4] = {B.off_origin_x, B.off_origin_y, B.off_zoom, B.off_sdl_renderer};
    for (uint32_t o : offs)
        if (o == 0 || o > 0x1F8) { log_line("NOT HOOKING: a renderer field offset from Lua is out of range (%u).", o); return false; }
    void** vt = *(void***)obj;
    if (!readable(vt, (RENDER_SLOT + 1) * sizeof(void*)) || !in_exe(vt)) {
        log_line("NOT HOOKING: the renderer's vtable is not inside DF's exe.");
        return false;
    }
    read_class_name(vt);
    void* tile = vt[TILE_SLOT];
    void* all = vt[ALL_SLOT];
    void* render = vt[RENDER_SLOT];
    if (!is_code(tile) || !is_code(all)) {
        log_line("NOT HOOKING: slot %zu or %zu of %s is no longer DF's own code; another mod has hooked it"
                 " (dflight hooks these same slots). Run without it.", TILE_SLOT, ALL_SLOT, B.renderer_class);
        return false;
    }
    if (!is_code(render) || tile == all || tile == render) {
        log_line("NOT HOOKING: %s's vtable does not look like the renderer's.", B.renderer_class);
        return false;
    }
    g_tile_original = (tile_fn)tile;
    g_all_original = (all_fn)all;
    if (!patch(&vt[TILE_SLOT], (void*)&tile_hook)) { log_line("NOT HOOKING: VirtualProtect failed (%lu).", GetLastError()); return false; }
    if (!patch(&vt[ALL_SLOT], (void*)&all_hook)) {
        patch(&vt[TILE_SLOT], tile);   // (both or neither)
        log_line("NOT HOOKING: VirtualProtect failed (%lu).", GetLastError());
        return false;
    }
    g_tile_slot = &vt[TILE_SLOT];
    g_all_slot = &vt[ALL_SLOT];
    log_line("hooked: %s, slot %zu (update_viewport_tile) at RVA 0x%llX, slot %zu (update_all) at RVA 0x%llX.",
             B.renderer_class, TILE_SLOT, (unsigned long long)((uintptr_t)tile - g_base),
             ALL_SLOT, (unsigned long long)((uintptr_t)all - g_base));
    return true;
}

// Puts DF's own functions back, each only if its slot still holds ours: if
// something else has patched over it since, writing back would undo that.
static void uninstall_hooks() {
    if (g_tile_slot) {
        if (*g_tile_slot == (void*)&tile_hook) patch(g_tile_slot, (void*)g_tile_original);
        else log_line("shutdown: slot %zu no longer holds this hook; left as it is.", TILE_SLOT);
    }
    if (g_all_slot) {
        if (*g_all_slot == (void*)&all_hook) patch(g_all_slot, (void*)g_all_original);
        else log_line("shutdown: slot %zu no longer holds this hook; left as it is.", ALL_SLOT);
    }
    if (g_tile_slot || g_all_slot) log_line("shutdown: slots put back.");
    B.hooked = 0;
}

// =====================================================================
// THE DFHOOKS ENTRY POINTS
// =====================================================================
// The chain loader calls libraries with a lower priority first; DFHack
// exports 100, so 200 runs this one's per-frame call after DFHack's.
extern "C" __declspec(dllexport) const int32_t dfhooks_priority = 200;

extern "C" __declspec(dllexport) void dfhooks_init() {
    g_log = fopen("torchlight_hook.log", "w");
    g_base = (uintptr_t)GetModuleHandleW(nullptr);
    LARGE_INTEGER f;
    QueryPerformanceFrequency(&f);
    g_us_per_tick = 1e6 / (double)f.QuadPart;
    log_line("Torchlight hook DLL, layout %u (stage 6G). DF image base 0x%llX.", LAYOUT, (unsigned long long)g_base);

    // ---- THE BLOCK, PUBLISHED ----
    // Published even when disabled, so Lua can say why nothing happens.
    memcpy(B.magic, "TLHOOK01", 8);
    B.layout = LAYOUT;
    B.night_rgb = B.under_rgb = B.full_rgb = 0xFFFFFF;   // (nothing darkened until Lua sends the settings)
    B.force_phase = B.force_moon = B.force_cover = -1;   // (FORCING off)
    B.torch_radius = 6;
    B.fire_radius = 6;
    B.held_torch_radius = 6; B.held_torch_rgb = 0x996737;
    B.lantern_radius = 8; B.lantern_rgb = 0xCCA362;
    B.lamppost_radius = 10; B.lamppost_rgb = 0xD9AD68;
    B.campfire_radius = 10; B.campfire_rgb = 0xB37840;
    for (int i = 0; i < MAT_KINDS; i++) { B.mat_radius[i] = 1; B.mat_gain[i] = 40; }
    B.bloom_strength = 70;
    B.haze_strength = 50;
    B.cycle_ticks = 1200;
    B.dusk_ticks = 100;
    B.sdl_ok = find_sdl() ? 1 : 0;
    if (!B.sdl_ok) log_line("SDL2.dll's drawing functions not found: nothing will be drawn.");
    char addr[32];
    snprintf(addr, sizeof addr, "%llX", (unsigned long long)(uintptr_t)&g_block);
    // _putenv_s updates the C runtime's environment, which DFHack's Lua
    // reads through os.getenv (both use the shared UCRT, as Stockhook found).
    if (_putenv_s("TORCHLIGHT_BLOCK", addr) != 0) log_line("could not publish TORCHLIGHT_BLOCK.");
    else log_line("block published at 0x%s (%u bytes).", addr, (unsigned)sizeof(Block));

    if (GetFileAttributesA("torchlight_hook.disable") != INVALID_FILE_ATTRIBUTES) {
        g_disabled = true;
        log_line("torchlight_hook.disable present: doing nothing this session.");
    }
}

// Game thread, once a frame, before DF fills the screen buffers (the main
// thread is waiting): patches the slots when Lua asks, takes up turning
// the lighting on or off (with the full redraw that makes every tile take
// it), and makes this frame's plan.
extern "C" __declspec(dllexport) void dfhooks_prerender() {
    B.prerender_calls++;
    if (g_disabled) return;
    if (B.install && !B.hooked && !B.install_failed) {
        if (install_hooks()) B.hooked = 1;
        else B.install_failed = 1;
    }
    if (!B.hooked) return;
    if (B.change != B.change_done) {
        const bool was_on = g_draw_on;
        g_draw_on = B.enabled != 0;
        if (g_draw_on != was_on) {
            int16_t* ff = (int16_t*)(uintptr_t)B.force_full;
            if (*ff < 1) *ff = 1;
            B.full_redraws++;
            // nothing counts as lit any more: on, every cell is lit afresh
            if (g_drawn) memset(g_drawn, 0, (size_t)g_alloc_cells * 16);
            if (g_drawn_add) memset(g_drawn_add, 0, (size_t)g_alloc_cells * 16);
        }
        log_line("change %u: lighting %s.", B.change, g_draw_on ? "on" : "off");
        B.change_done = B.change;
    }
    if (g_draw_on) plan();
    else g_plan_ready = false;
}

extern "C" __declspec(dllexport) void dfhooks_shutdown() {
    g_draw_on = false;
    uninstall_hooks();
    log_line("shutdown: prerender %lld, plans %lld, frames %lld, lit frames %lld; cells drawn by DF %lld,"
             " redrawn here %lld; full frames %lld; unplanned frames %lld; full redraws %lld;"
             " plan %.1f us a frame on average (%.1f at most), draw %.1f (%.1f at most).",
             (long long)B.prerender_calls, (long long)B.plans, (long long)B.frames, (long long)B.frames_lit,
             (long long)B.df_cells, (long long)B.own_cells, (long long)B.full_frames, (long long)B.unplanned,
             (long long)B.full_redraws, B.plans ? B.plan_us_total / (double)B.plans : 0.0, B.plan_us_max,
             B.frames_lit ? B.draw_us_total / (double)B.frames_lit : 0.0, B.draw_us_max);
    free(g_cls); free(g_cell_rgb); free(g_corner); free(g_add_rgb); free(g_add_corner);
    free(g_drawn); free(g_drawn_add); free(g_mark); free(g_list);
    free(g_cell_z); free(g_light); free(g_cell_tile); free(g_glow); free(g_fields);
    if (g_log) { fclose(g_log); g_log = nullptr; }
}