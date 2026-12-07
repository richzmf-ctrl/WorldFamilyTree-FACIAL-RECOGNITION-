// Compiles the parts of dlib needed for face encodings (threads + CPU DNN kernels).
// dlib is fetched by scripts/fetch_dependencies.sh into Vendor/dlib.
#include <dlib/test_for_odr_violations.cpp>
#include <dlib/threads/multithreaded_object_extension.cpp>
#include <dlib/threads/threaded_object_extension.cpp>
#include <dlib/threads/threads_kernel_1.cpp>
#include <dlib/threads/threads_kernel_2.cpp>
#include <dlib/threads/threads_kernel_shared.cpp>
#include <dlib/threads/thread_pool_extension.cpp>
#include <dlib/threads/async.cpp>
#include <dlib/misc_api/misc_api_kernel_1.cpp>
#include <dlib/misc_api/misc_api_kernel_2.cpp>
#include <dlib/cuda/cpu_dlib.cpp>
#include <dlib/cuda/tensor_tools.cpp>
