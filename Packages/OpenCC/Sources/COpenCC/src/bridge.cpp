#include "COpenCC.h"

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <list>
#include <memory>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#include "Conversion.hpp"
#include "ConversionChain.hpp"
#include "Dict.hpp"
#include "DictGroup.hpp"
#include "MarisaDict.hpp"
#include "MaxMatchSegmentation.hpp"
#include "PrefixMatch.hpp"
#include "Segments.hpp"
#include "TextDict.hpp"
#include "UTF8Util.hpp"

using namespace opencc;

struct opencc_dict_handle {
  DictPtr dict;
};

struct MappedPass {
  std::shared_ptr<PrefixMatch> prefixMatch;
  ConversionPtr conversion;
};

struct opencc_pipeline_handle {
  std::vector<MappedPass> normalization;
  SegmentationPtr segmentation;
  std::vector<MappedPass> chain;
  ConversionChainPtr fastChain;
};

namespace {

int32_t utf16Length(const char* data, size_t len) {
  int32_t count = 0;
  size_t i = 0;
  while (i < len) {
    unsigned char c = static_cast<unsigned char>(data[i]);
    if (c < 0x80) {
      count += 1;
      i += 1;
    } else if ((c & 0xE0) == 0xC0) {
      count += 1;
      i += (i + 2 <= len) ? 2 : 1;
    } else if ((c & 0xF0) == 0xE0) {
      count += 1;
      i += (i + 3 <= len) ? 3 : 1;
    } else if ((c & 0xF8) == 0xF0) {
      if (i + 4 <= len) {
        count += 2;
        i += 4;
      } else {
        count += 1;
        i += 1;
      }
    } else {
      count += 1;
      i += 1;
    }
  }
  return count;
}

std::pair<size_t, size_t> commonAffixes(std::string_view a, std::string_view b) {
  size_t prefix = 0;
  while (prefix < a.size() && prefix < b.size()) {
    size_t lenA = UTF8Util::NextCharLength(a.data() + prefix);
    size_t lenB = UTF8Util::NextCharLength(b.data() + prefix);
    if (lenA == 0 || lenA != lenB || prefix + lenA > a.size() || prefix + lenB > b.size()) {
      break;
    }
    if (std::memcmp(a.data() + prefix, b.data() + prefix, lenA) != 0) {
      break;
    }
    prefix += lenA;
  }

  size_t remA = a.size() - prefix;
  size_t remB = b.size() - prefix;
  size_t suffix = 0;
  while (suffix < remA && suffix < remB &&
         a[a.size() - 1 - suffix] == b[b.size() - 1 - suffix]) {
    suffix += 1;
  }
  while (suffix > 0) {
    unsigned char lead = static_cast<unsigned char>(a[a.size() - suffix]);
    if ((lead & 0xC0) != 0x80) {
      break;
    }
    suffix -= 1;
  }
  return {prefix, suffix};
}

void runPassMapped(const MappedPass& pass,
                   std::string_view input,
                   std::string* output,
                   std::vector<opencc_span_t>* spans) {
  output->clear();
  spans->clear();
  if (input.empty()) {
    return;
  }
  output->reserve(input.size() + input.size() / 5);

  const char* data = input.data();
  const char* end = data + input.size();
  int32_t srcPos = 0;
  int32_t dstPos = 0;

  for (const char* pstr = data; pstr < end;) {
    size_t remaining = static_cast<size_t>(end - pstr);
    const PrefixMatchView matched = pass.prefixMatch->MatchPrefixView(pstr, remaining);
    if (!matched.matched) {
      size_t len = UTF8Util::NextIdeographicDescriptionSequenceLength(pstr, remaining);
      if (len == 0) {
        len = UTF8Util::NextCharLength(pstr);
      }
      if (len > remaining) {
        len = remaining;
      }
      len += pass.prefixMatch->SkipUnmatchable(pstr + len, remaining - len);
      output->append(pstr, len);
      int32_t u16 = utf16Length(pstr, len);
      srcPos += u16;
      dstPos += u16;
      pstr += len;
    } else {
      size_t keyLen = matched.keyLength;
      if (keyLen > remaining) {
        keyLen = remaining;
      }
      std::string_view key(pstr, keyLen);
      std::string_view val = matched.value;
      output->append(val.data(), val.size());

      auto [preBytes, sufBytes] = commonAffixes(key, val);
      int32_t preU16 = utf16Length(key.data(), preBytes);
      int32_t coreSrcU16 = utf16Length(key.data() + preBytes, key.size() - preBytes - sufBytes);
      int32_t coreDstU16 = utf16Length(val.data() + preBytes, val.size() - preBytes - sufBytes);
      int32_t sufU16 = utf16Length(key.data() + key.size() - sufBytes, sufBytes);

      if (coreSrcU16 != coreDstU16) {
        spans->push_back(opencc_span_t{
            srcPos + preU16,
            srcPos + preU16 + coreSrcU16,
            dstPos + preU16,
            dstPos + preU16 + coreDstU16,
        });
      }

      srcPos += preU16 + coreSrcU16 + sufU16;
      dstPos += preU16 + coreDstU16 + sufU16;
      pstr += keyLen;
    }
  }
}

int32_t invLeft(const std::vector<opencc_span_t>& m, int32_t b) {
  auto it = std::lower_bound(
      m.begin(), m.end(), b,
      [](const opencc_span_t& s, int32_t value) { return s.dst_start < value; });
  if (it != m.end() && it->dst_start == b) {
    return it->src_start;
  }
  if (it == m.begin()) {
    return b;
  }
  --it;
  return it->src_end + (b - it->dst_end);
}

int32_t invRight(const std::vector<opencc_span_t>& m, int32_t b) {
  auto it = std::upper_bound(
      m.begin(), m.end(), b,
      [](int32_t value, const opencc_span_t& s) { return value < s.dst_end; });
  if (it == m.begin()) {
    return b;
  }
  --it;
  return it->src_end + (b - it->dst_end);
}

int32_t fwdLeft(const std::vector<opencc_span_t>& m, int32_t b) {
  auto it = std::lower_bound(
      m.begin(), m.end(), b,
      [](const opencc_span_t& s, int32_t value) { return s.src_start < value; });
  if (it != m.end() && it->src_start == b) {
    return it->dst_start;
  }
  if (it == m.begin()) {
    return b;
  }
  --it;
  return it->dst_end + (b - it->src_end);
}

int32_t fwdRight(const std::vector<opencc_span_t>& m, int32_t b) {
  auto it = std::upper_bound(
      m.begin(), m.end(), b,
      [](int32_t value, const opencc_span_t& s) { return value < s.src_end; });
  if (it == m.begin()) {
    return b;
  }
  --it;
  return it->dst_end + (b - it->src_end);
}

std::vector<opencc_span_t> composeSpans(const std::vector<opencc_span_t>& m1,
                                        const std::vector<opencc_span_t>& m2) {
  if (m1.empty()) {
    return m2;
  }
  if (m2.empty()) {
    return m1;
  }

  struct BInterval {
    int32_t start;
    int32_t end;
  };

  std::vector<BInterval> intervals;
  intervals.reserve(m1.size() + m2.size());
  for (const auto& s : m1) {
    intervals.push_back({s.dst_start, s.dst_end});
  }
  for (const auto& s : m2) {
    intervals.push_back({s.src_start, s.src_end});
  }
  std::sort(intervals.begin(), intervals.end(), [](const BInterval& a, const BInterval& b) {
    return a.start != b.start ? a.start < b.start : a.end < b.end;
  });

  std::vector<BInterval> merged;
  merged.reserve(intervals.size());
  for (const auto& iv : intervals) {
    if (merged.empty()) {
      merged.push_back(iv);
      continue;
    }
    auto& back = merged.back();
    bool overlaps = iv.start < back.end ||
                    (iv.start == back.end && (back.start == back.end || iv.start == iv.end));
    if (overlaps) {
      if (iv.end > back.end) {
        back.end = iv.end;
      }
    } else {
      merged.push_back(iv);
    }
  }

  std::vector<opencc_span_t> composed;
  composed.reserve(merged.size());
  for (const auto& iv : merged) {
    int32_t a0 = invLeft(m1, iv.start);
    int32_t a1 = invRight(m1, iv.end);
    int32_t c0 = fwdLeft(m2, iv.start);
    int32_t c1 = fwdRight(m2, iv.end);
    if (a0 == a1 && c0 == c1) {
      continue;
    }
    composed.push_back(opencc_span_t{a0, a1, c0, c1});
  }
  return composed;
}

void runChainMapped(const std::vector<MappedPass>& passes,
                    std::string_view input,
                    std::string* output,
                    std::vector<opencc_span_t>* spans) {
  if (passes.empty()) {
    output->assign(input.data(), input.size());
    spans->clear();
    return;
  }
  runPassMapped(passes[0], input, output, spans);
  if (passes.size() == 1) {
    return;
  }
  std::string nextText;
  std::vector<opencc_span_t> nextSpans;
  for (size_t i = 1; i < passes.size(); ++i) {
    runPassMapped(passes[i], std::string_view(*output), &nextText, &nextSpans);
    *spans = composeSpans(*spans, nextSpans);
    output->swap(nextText);
  }
}

char* copyString(const std::string& str) {
  char* buf = static_cast<char*>(std::malloc(str.size() + 1));
  if (!buf) {
    return nullptr;
  }
  if (!str.empty()) {
    std::memcpy(buf, str.data(), str.size());
  }
  buf[str.size()] = '\0';
  return buf;
}

} // namespace

opencc_dict_t opencc_dict_load_ocd2(const char* path) {
  if (!path) {
    return nullptr;
  }
  FILE* fp = std::fopen(path, "rb");
  if (!fp) {
    return nullptr;
  }
  try {
    MarisaDictPtr dict = MarisaDict::NewFromFile(fp);
    std::fclose(fp);
    return new opencc_dict_handle{dict};
  } catch (...) {
    std::fclose(fp);
    return nullptr;
  }
}

opencc_dict_t opencc_dict_load_txt(const char* path) {
  if (!path) {
    return nullptr;
  }
  FILE* fp = std::fopen(path, "rb");
  if (!fp) {
    return nullptr;
  }
  try {
    TextDictPtr dict = TextDict::NewFromFile(fp);
    std::fclose(fp);
    return new opencc_dict_handle{dict};
  } catch (...) {
    std::fclose(fp);
    return nullptr;
  }
}

opencc_dict_t opencc_dict_create_group(const opencc_dict_t* dicts, size_t count, int is_union) {
  if (!dicts || count == 0) {
    return nullptr;
  }
  std::list<DictPtr> list;
  for (size_t i = 0; i < count; ++i) {
    if (!dicts[i] || !dicts[i]->dict) {
      return nullptr;
    }
    list.push_back(dicts[i]->dict);
  }
  DictPtr group;
  if (is_union) {
    group = DictGroupPtr(new UnionDictGroup(list));
  } else {
    group = DictGroupPtr(new DictGroup(list, DictGroupMatchPolicy::ShortCircuit));
  }
  return new opencc_dict_handle{group};
}

void opencc_dict_release(opencc_dict_t dict) {
  delete dict;
}

opencc_pipeline_t opencc_pipeline_create(const opencc_dict_t* normalization_dicts,
                                         size_t normalization_count,
                                         opencc_dict_t segmentation_dict,
                                         const opencc_dict_t* chain_dicts,
                                         size_t chain_count) {
  auto* pipeline = new opencc_pipeline_handle();
  for (size_t i = 0; i < normalization_count; ++i) {
    if (normalization_dicts && normalization_dicts[i] && normalization_dicts[i]->dict) {
      DictPtr d = normalization_dicts[i]->dict;
      pipeline->normalization.push_back(MappedPass{
          std::make_shared<PrefixMatch>(d),
          std::make_shared<Conversion>(d),
      });
    }
  }
  if (segmentation_dict && segmentation_dict->dict) {
    pipeline->segmentation = std::make_shared<MaxMatchSegmentation>(segmentation_dict->dict);
  }
  std::list<ConversionPtr> fastList;
  for (size_t i = 0; i < chain_count; ++i) {
    if (chain_dicts && chain_dicts[i] && chain_dicts[i]->dict) {
      DictPtr d = chain_dicts[i]->dict;
      auto conv = std::make_shared<Conversion>(d);
      pipeline->chain.push_back(MappedPass{
          std::make_shared<PrefixMatch>(d),
          conv,
      });
      fastList.push_back(conv);
    }
  }
  pipeline->fastChain = std::make_shared<ConversionChain>(fastList);
  return pipeline;
}

void opencc_pipeline_destroy(opencc_pipeline_t pipeline) {
  delete pipeline;
}

char* opencc_pipeline_convert(opencc_pipeline_t pipeline,
                              const char* input,
                              size_t input_length,
                              size_t* output_length) {
  if (!pipeline || (!input && input_length > 0)) {
    if (output_length) *output_length = 0;
    return nullptr;
  }

  std::string current(input ? input : "", input_length);
  for (const auto& norm : pipeline->normalization) {
    std::string next;
    norm.conversion->AppendConverted(std::string_view(current), &next);
    current.swap(next);
  }

  std::string converted;
  converted.reserve(current.size() + current.size() / 5);
  if (!pipeline->segmentation) {
    pipeline->fastChain->AppendConvertedSegment(std::string_view(current), &converted);
  } else {
    const SegmentsPtr segments = pipeline->segmentation->Segment(std::string_view(current));
    for (const char* segment : *segments) {
      pipeline->fastChain->AppendConvertedSegment(segment, &converted);
    }
  }

  if (output_length) {
    *output_length = converted.size();
  }
  return copyString(converted);
}

opencc_mapped_result_t opencc_pipeline_convert_mapped(opencc_pipeline_t pipeline,
                                                      const char* input,
                                                      size_t input_length) {
  opencc_mapped_result_t empty{nullptr, 0, nullptr, 0};
  if (!pipeline || (!input && input_length > 0)) {
    return empty;
  }

  std::string_view original(input ? input : "", input_length);
  std::string normText;
  std::vector<opencc_span_t> normSpans;
  if (pipeline->normalization.empty()) {
    normText.assign(original.data(), original.size());
  } else {
    runChainMapped(pipeline->normalization, original, &normText, &normSpans);
  }

  std::string mainText;
  std::vector<opencc_span_t> mainSpans;
  if (!pipeline->segmentation) {
    runChainMapped(pipeline->chain, std::string_view(normText), &mainText, &mainSpans);
  } else {
    const SegmentsPtr segments = pipeline->segmentation->Segment(std::string_view(normText));
    mainText.reserve(normText.size() + normText.size() / 5);
    int32_t segSrcOffset = 0;
    int32_t segDstOffset = 0;
    std::string segOut;
    std::vector<opencc_span_t> segSpans;

    for (const char* rawSeg : *segments) {
      std::string_view seg(rawSeg);
      int32_t segSrcLen = utf16Length(seg.data(), seg.size());
      runChainMapped(pipeline->chain, seg, &segOut, &segSpans);
      int32_t segDstLen = utf16Length(segOut.data(), segOut.size());
      for (const auto& s : segSpans) {
        mainSpans.push_back(opencc_span_t{
            s.src_start + segSrcOffset,
            s.src_end + segSrcOffset,
            s.dst_start + segDstOffset,
            s.dst_end + segDstOffset,
        });
      }
      mainText.append(segOut);
      segSrcOffset += segSrcLen;
      segDstOffset += segDstLen;
    }
  }

  std::vector<opencc_span_t> finalSpans =
      normSpans.empty() ? std::move(mainSpans) : composeSpans(normSpans, mainSpans);

  opencc_mapped_result_t result{};
  result.text = copyString(mainText);
  result.text_length = mainText.size();
  result.span_count = finalSpans.size();
  if (!finalSpans.empty()) {
    result.spans = static_cast<opencc_span_t*>(
        std::malloc(finalSpans.size() * sizeof(opencc_span_t)));
    if (result.spans) {
      std::memcpy(result.spans, finalSpans.data(), finalSpans.size() * sizeof(opencc_span_t));
    } else {
      result.span_count = 0;
    }
  }
  return result;
}

void opencc_free_string(char* str) {
  std::free(str);
}

void opencc_free_mapped_result(opencc_mapped_result_t result) {
  std::free(result.text);
  std::free(result.spans);
}
