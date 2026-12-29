// One mark per 8192 words requested, including successful in-place growth.
// One callback per marked allocation, even if it spans many marks.
extern fn wt_word_phase() -> i64 = "wt_word_phase";
extern fn wt_word_sample(hits: i64, size: i64) -> i32 = "wt_word_sample";

var profile_calls: i64 = 0;
var profile_words: i64 = 0;
var profile_offset: i64 = 0;

fn word_request(n: i64) {
    if profile_calls == 0 { profile_offset = wt_word_phase(); }
    let at = (profile_words + profile_offset) >> 13;
    profile_calls += 1;
    profile_words += n;
    let hits = ((profile_words + profile_offset) >> 13) - at;
    if hits != 0 { let _ = wt_word_sample(hits, n); }
}

// Sparse word views require scalar exports.
export fn wt_word_requests() -> i64 { return profile_calls; }
export fn wt_word_total() -> i64 { return profile_words; }
