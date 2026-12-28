#pragma once

// Marks the lifetime of an explicit whole-project impact measurement.
class AssemblyImpactActivity {
  public:
#ifdef __APPLE__
    explicit AssemblyImpactActivity(bool requested);
    ~AssemblyImpactActivity();
#else
    explicit AssemblyImpactActivity(bool) {}
#endif

    AssemblyImpactActivity(const AssemblyImpactActivity&) = delete;
    AssemblyImpactActivity& operator=(const AssemblyImpactActivity&) = delete;

  private:
#ifdef __APPLE__
    void* token_ = nullptr;
#endif
};
