#pragma once

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct opencc_dict_handle* opencc_dict_t;
typedef struct opencc_pipeline_handle* opencc_pipeline_t;

typedef struct {
    int32_t src_start;
    int32_t src_end;
    int32_t dst_start;
    int32_t dst_end;
} opencc_span_t;

typedef struct {
    char* text;
    size_t text_length;
    opencc_span_t* spans;
    size_t span_count;
} opencc_mapped_result_t;

opencc_dict_t opencc_dict_load_ocd2(const char* path);
opencc_dict_t opencc_dict_load_txt(const char* path);
opencc_dict_t opencc_dict_create_group(const opencc_dict_t* dicts, size_t count, int is_union);
void opencc_dict_release(opencc_dict_t dict);

opencc_pipeline_t opencc_pipeline_create(
    const opencc_dict_t* normalization_dicts,
    size_t normalization_count,
    opencc_dict_t segmentation_dict,
    const opencc_dict_t* chain_dicts,
    size_t chain_count
);
void opencc_pipeline_destroy(opencc_pipeline_t pipeline);

char* opencc_pipeline_convert(
    opencc_pipeline_t pipeline,
    const char* input,
    size_t input_length,
    size_t* output_length
);

opencc_mapped_result_t opencc_pipeline_convert_mapped(
    opencc_pipeline_t pipeline,
    const char* input,
    size_t input_length
);

void opencc_free_string(char* str);
void opencc_free_mapped_result(opencc_mapped_result_t result);

#ifdef __cplusplus
}
#endif
