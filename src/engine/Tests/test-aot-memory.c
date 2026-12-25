// Saved translations without a file: a run finds its own again, also after they moved to the temporary file. Build like test-aot-frame.c.
#include "../Sources/CEngine/aot_cache.c"
#include <assert.h>

#define BLOCKS 60000U // of 864 bytes: many chunks

// Takes the blocks out of the cache, or records them. Returns how many were there.
static uint32_t use(AotCache *c) {
    uint32_t hits = 0;
    for (uint32_t i = 0; i < BLOCKS; i++) {
        uint32_t code[200];
        AotBlockView found, block = {.key = {.page_hash = i + 1U, .abi_hash = 7}, .code = code, .code_words = 200, .t2_patch_word_off = AOT_NO_PATCH_WORD};
        for (uint32_t w = 0; w < 200; w++) code[w] = i * 1000U + w;
        if (aot_lookup(c, &block.key, &found)) {
            assert(found.code_words == 200 && !memcmp(found.code, code, sizeof code));
            hits++;
        } else assert(aot_record(c, &block));
    }
    return hits;
}

int main(void) {
    assert(!aot_open("", 7, 0));
    AotCache *c = aot_open(NULL, 7, 0);
    assert(c && use(c) == 0);
    aot_async_save_worker(c);
    assert(c->arena_file && c->dirty_since_save == 0);
    assert(use(c) == BLOCKS);
    assert(!aot_save(c));
    aot_close(c, true);
    puts("PASS saved translations without a file");
}
