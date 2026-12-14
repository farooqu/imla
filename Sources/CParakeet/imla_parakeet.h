#ifndef IMLA_PARAKEET_H
#define IMLA_PARAKEET_H
#include <stdint.h>

typedef struct transcribe_session imla_parakeet;

// A null return means success. Error strings are owned by the runtime.
const char *imla_parakeet_open(const char *path, imla_parakeet **out);
void imla_parakeet_close(imla_parakeet *session);
const char *imla_parakeet_run(imla_parakeet *session, const float *pcm, int32_t count,
                             const char *const *terms, int32_t term_count, const char **text);
#endif
