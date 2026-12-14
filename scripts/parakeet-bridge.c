#include "imla_parakeet.h"
#include "transcribe.h"

const char *imla_parakeet_open(const char *path, imla_parakeet **out) {
    struct transcribe_model_load_params load;
    transcribe_model_load_params_init(&load);
    load.backend = TRANSCRIBE_BACKEND_METAL;

    transcribe_status status = transcribe_open(path, &load, NULL, out);
    if (status != TRANSCRIBE_OK) return transcribe_status_string(status);
    if (!transcribe_model_supports(transcribe_get_model(*out), TRANSCRIBE_FEATURE_VOCABULARY)) {
        transcribe_session_free(*out);
        *out = NULL;
        return "This model does not support vocabulary steering";
    }
    return NULL;
}

void imla_parakeet_close(imla_parakeet *session) {
    transcribe_session_free(session);
}

const char *imla_parakeet_run(imla_parakeet *session, const float *pcm, int32_t count,
                             const char *const *terms, int32_t term_count, const char **text) {
    struct transcribe_run_params params;
    transcribe_run_params_init(&params);
    params.language = "en";
    params.timestamps = TRANSCRIBE_TIMESTAMPS_NONE;
    params.vocabulary = terms;
    params.n_vocabulary = term_count;

    transcribe_status status = transcribe_run(session, pcm, count, &params);
    if (status != TRANSCRIBE_OK) return transcribe_status_string(status);
    *text = transcribe_full_text(session);
    return NULL;
}
