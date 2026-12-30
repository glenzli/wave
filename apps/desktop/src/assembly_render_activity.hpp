#pragma once

// Keeps user-requested audio delivery and impact scans scheduled in the background.
class AssemblyRenderActivity {
  public:
#ifdef __APPLE__
    explicit AssemblyRenderActivity(bool requested);
    ~AssemblyRenderActivity();
#else
    explicit AssemblyRenderActivity(bool) {}
#endif

    AssemblyRenderActivity(const AssemblyRenderActivity&) = delete;
    AssemblyRenderActivity& operator=(const AssemblyRenderActivity&) = delete;

  private:
#ifdef __APPLE__
    void* token_ = nullptr;
#endif
};
