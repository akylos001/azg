/* C shim for FreeType + Fontconfig so Zig does not depend on their struct layouts. */
#include <ft2build.h>
#include FT_FREETYPE_H
#include <fontconfig/fontconfig.h>
#include <string.h>
#include <stdlib.h>

static FT_Library g_lib = NULL;

typedef struct {
    FT_Face face;
    FT_Face fallback;
} AzgFont;

static const char *match_font(const char *pattern_str) {
    static char path[4096];
    FcPattern *pat = FcNameParse((const FcChar8 *)pattern_str);
    if (!pat) return NULL;
    FcConfigSubstitute(NULL, pat, FcMatchPattern);
    FcDefaultSubstitute(pat);
    FcResult res;
    FcPattern *m = FcFontMatch(NULL, pat, &res);
    const char *out = NULL;
    if (m) {
        FcChar8 *file = NULL;
        if (FcPatternGetString(m, FC_FILE, 0, &file) == FcResultMatch && file) {
            strncpy(path, (const char *)file, sizeof(path) - 1);
            path[sizeof(path) - 1] = 0;
            out = path;
        }
        FcPatternDestroy(m);
    }
    FcPatternDestroy(pat);
    return out;
}

void *azg_font_create(void) {
    if (!g_lib && FT_Init_FreeType(&g_lib)) return NULL;
    FcInit();
    AzgFont *f = calloc(1, sizeof(AzgFont));
    if (!f) return NULL;
    const char *p = match_font("sans-serif");
    if (p) FT_New_Face(g_lib, p, 0, &f->face);
    const char *cjk = match_font("sans-serif:lang=zh-cn");
    if (cjk) FT_New_Face(g_lib, cjk, 0, &f->fallback);
    if (!f->face && !f->fallback) { free(f); return NULL; }
    return f;
}

void azg_font_destroy(void *fp) {
    AzgFont *f = fp;
    if (!f) return;
    if (f->face) FT_Done_Face(f->face);
    if (f->fallback) FT_Done_Face(f->fallback);
    free(f);
}

static FT_Face pick(AzgFont *f, unsigned long cp, int px) {
    FT_Face a = f->face, b = f->fallback;
    if (a && FT_Get_Char_Index(a, cp) != 0) { FT_Set_Pixel_Sizes(a, 0, px); return a; }
    if (b && FT_Get_Char_Index(b, cp) != 0) { FT_Set_Pixel_Sizes(b, 0, px); return b; }
    FT_Face d = a ? a : b;
    if (d) FT_Set_Pixel_Sizes(d, 0, px);
    return d;
}

/* Render glyph; returns alpha bitmap info. */
int azg_font_glyph(void *fp, unsigned long cp, int px,
                   const unsigned char **buf, int *w, int *h, int *pitch,
                   int *left, int *top, int *advance, int *mono) {
    AzgFont *f = fp;
    FT_Face face = pick(f, cp, px);
    if (!face) return -1;
    if (FT_Load_Char(face, cp, FT_LOAD_RENDER)) return -1;
    FT_GlyphSlot g = face->glyph;
    *buf = g->bitmap.buffer;
    *w = (int)g->bitmap.width;
    *h = (int)g->bitmap.rows;
    *pitch = g->bitmap.pitch;
    *left = g->bitmap_left;
    *top = g->bitmap_top;
    *advance = (int)(g->advance.x >> 6);
    *mono = g->bitmap.pixel_mode == FT_PIXEL_MODE_MONO;
    return 0;
}

int azg_font_advance(void *fp, unsigned long cp, int px) {
    AzgFont *f = fp;
    FT_Face face = pick(f, cp, px);
    if (!face) return px / 2;
    if (FT_Load_Char(face, cp, FT_LOAD_DEFAULT)) return px / 2;
    return (int)(face->glyph->advance.x >> 6);
}

int azg_font_ascender(void *fp, int px) {
    AzgFont *f = fp;
    FT_Face face = f->face ? f->face : f->fallback;
    if (!face) return px;
    FT_Set_Pixel_Sizes(face, 0, px);
    return (int)(face->size->metrics.ascender >> 6);
}

int azg_font_height(void *fp, int px) {
    AzgFont *f = fp;
    FT_Face face = f->face ? f->face : f->fallback;
    if (!face) return px + px / 4;
    FT_Set_Pixel_Sizes(face, 0, px);
    return (int)(face->size->metrics.height >> 6);
}
