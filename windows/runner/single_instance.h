#ifndef RUNNER_SINGLE_INSTANCE_H_
#define RUNNER_SINGLE_INSTANCE_H_

// Single-instance decision (audit F-36/F-42): pure logic split
// from main.cpp so the rule is readable in one place. There is
// no Windows unit-test harness in this repo; this header is
// compile-verified by the Windows CI build (documented
// residual, audit F-42).
namespace paradise {

// True when this process must yield to the already-running
// instance: the named mutex existed before we created it.
inline bool ShouldYieldToExistingInstance(bool mutex_created,
                                          bool already_exists) {
  return mutex_created && already_exists;
}

}  // namespace paradise

#endif  // RUNNER_SINGLE_INSTANCE_H_
