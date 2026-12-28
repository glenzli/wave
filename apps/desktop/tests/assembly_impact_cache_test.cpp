#include "assembly_impact_cache.hpp"

#include <QSaveFile>
#include <QTemporaryDir>
#include <cassert>

namespace {

void write_source(const QString& path, const QByteArray& bytes) {
    QSaveFile file(path);
    assert(file.open(QIODevice::WriteOnly));
    assert(file.write(bytes) == bytes.size());
    assert(file.commit());
}

QVariantMap
mix(const QString& clipId,
    const QString& assetId,
    const QString& path,
    const QString& impulse,
    int revision = 5,
    int busGain = 0,
    int sourceRevision = 0) {
    const QVariantMap clip{
        {"id", clipId},
        {"assetId", assetId},
        {"sourceStartMillis", 100},
        {"sourceEndMillis", 200}
    };
    return {
        {"id", "project"},
        {"revisionId", revision},
        {"tracks", QVariantList{QVariantMap{{"clips", QVariantList{clip}}}}},
        {"buses", QVariantList{QVariantMap{{"gainCentibels", busGain}}}},
        {"clipSources",
         QVariantList{QVariantMap{
             {"clipId", clipId},
             {"path", path},
             {"impulseResponsePreparedPath", impulse},
             {"adjustmentRevisionId", sourceRevision}
         }}}
    };
}

} // namespace

int main() {
    QTemporaryDir directory;
    assert(directory.isValid());
    const QString original_path = directory.filePath("original");
    const QString candidate_path = directory.filePath("take");
    const QString impulse = directory.filePath("response");
    write_source(original_path, "ABCD");
    write_source(candidate_path, "EFGH");
    write_source(impulse, "IJKL");
    const auto original = mix("clip", "asset", original_path, impulse);
    const auto candidate = mix("clip-preview-1", "pending-1", candidate_path, impulse);
    const auto rebuilt_candidate = mix("clip-preview-2", "pending-2", candidate_path, impulse);
    const QVariantList edits{QVariantMap{{"start_ms", 100}, {"end_ms", 200}}};
    const QVariantList another_range{QVariantMap{{"start_ms", 100}, {"end_ms", 201}}};
    const auto input = AssemblyImpactCache::capture(original, candidate, edits, 700);
    assert(input);

    AssemblyImpactCache cache;
    assert(cache.find(*input).isEmpty());
    QVariantMap failed{{"unavailable", true}};
    assert(cache.remember(*input, failed));
    assert(cache.find(*input).isEmpty());
    QVariantMap result{{"project_wide", true}, {"tail_cue_frame", 5311}};
    assert(cache.remember(*input, result));
    const auto receipt = result.value("measurement_id").toString();
    assert(!receipt.isEmpty() && cache.current(receipt));

    const auto lookup = [&](const QVariantMap& base,
                            const QVariantMap& take,
                            const QVariantList& ranges,
                            qint64 end) {
        const auto key = AssemblyImpactCache::capture(base, take, ranges, end);
        assert(key);
        return cache.find(*key);
    };
    assert(lookup(original, rebuilt_candidate, edits, 700) == result);
    assert(lookup(original, rebuilt_candidate, another_range, 700).isEmpty());
    assert(lookup(original, rebuilt_candidate, edits, 701).isEmpty());
    assert(
        lookup(mix("clip", "asset", original_path, impulse, 6), candidate, edits, 700).isEmpty()
    );
    assert(lookup(
               original,
               mix("clip-preview-1", "pending-1", candidate_path, impulse, 5, -30),
               edits,
               700
    )
               .isEmpty());
    assert(lookup(
               original,
               mix("clip-preview-1", "pending-1", candidate_path, impulse, 5, 0, 3),
               edits,
               700
    )
               .isEmpty());

    // An on-disk replacement at the same path and length cannot restore a result.
    write_source(candidate_path, "MNOP");
    assert(!cache.current(receipt));
    assert(!cache.remember(*input, result));
    assert(lookup(original, rebuilt_candidate, edits, 700).isEmpty());
    const auto with_new_take = AssemblyImpactCache::capture(original, candidate, edits, 700);
    assert(with_new_take && cache.remember(*with_new_take, result));
    const auto current_receipt = result.value("measurement_id").toString();
    write_source(impulse, "QRST");
    assert(!cache.current(current_receipt));
    assert(lookup(original, rebuilt_candidate, edits, 700).isEmpty());

    for (qint64 end = 700; end < 710; ++end) {
        const auto next = AssemblyImpactCache::capture(original, candidate, edits, end);
        assert(next && cache.remember(*next, result));
    }
    assert(lookup(original, rebuilt_candidate, edits, 700).isEmpty());
    assert(lookup(original, rebuilt_candidate, edits, 709) == result);
    cache.clear();
    assert(!cache.current(result.value("measurement_id").toString()));
    assert(lookup(original, rebuilt_candidate, edits, 709).isEmpty());
}
