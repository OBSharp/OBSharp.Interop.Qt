# =============================================================================
# Qt 绑定生成
#
# 在 obs-deps.cmake 之后 include 本文件：解析 Qt 头文件、调用
# OBSharp.Interop.NativeBindGenerator 生成 C++ shim 与 C# 绑定，并把生成结果
# 整理进 src/OBSharp.Interop.Qt.runtime/Generated/。
#
# 输入（可在 include 之前设置）：
#   OBSHARP_QT_MODULES            要绑定的 Qt 模块（不带 Qt 前缀）
#   OBSHARP_QT_INCLUDE_DIR        显式指定 Qt 头文件根目录
#   OBSHARP_CLANG_TARGET_TRIPLE   显式指定 clang target triple
#   OBSHARP_SOURCEGEN_NATIVE_ONLY 只生成原生 shim（ON/OFF）
#
# 环境变量：
#   OBSHARP_NATIVE_BIND_GENERATOR  整条生成器命令，取代默认的
#                                  `dotnet tool run OBSharp.Interop.NativeBindGenerator --`，
#                                  用于直接从源码联调生成器。
#
# 产物（Generated/ 下，每次配置期清空重建）：
#   type_define/     类型定义
#   native_method/   LibraryImport 原生导入声明
#   managed_method/  托管封装（方法、属性、事件）
#   constant/        常量
#   *.h / *.pch.h / *.cpp / *.cmake / cpp_shim_libraries.txt  C++ shim 及其清单
#   generated-modules.cmake  交给 src/OBSharp.Interop.Qt.runtime/CMakeLists.txt
# =============================================================================

include_guard(GLOBAL)

# -----------------------------------------------------------------------------
# 配置与输出布局
# -----------------------------------------------------------------------------

if(NOT DEFINED OBSHARP_QT_MODULES)
  set(OBSHARP_QT_MODULES
    Concurrent
    Core
    Designer
    Gui
    Multimedia
    MultimediaWidgets
    Network
    OpenGL
    OpenGLWidgets
    SpatialAudio
    Svg
    SvgWidgets
    UiTools
    Widgets
    Xml
  )
endif()

foreach(_module IN LISTS OBSHARP_QT_MODULES)
  if(NOT _module MATCHES "^[A-Za-z][A-Za-z0-9]*$")
    message(FATAL_ERROR "OBSharp: 非法的 Qt 模块名：${_module}")
  endif()
endforeach()

if(NOT OBSHARP_QT_MODULES)
  message(FATAL_ERROR "OBSharp: 至少需要指定一个 Qt 模块。")
endif()

if(NOT DEFINED OBSHARP_SOURCEGEN_NATIVE_ONLY)
  set(OBSHARP_SOURCEGEN_NATIVE_ONLY OFF)
endif()

get_filename_component(_obsharp_project_root "${CMAKE_CURRENT_LIST_DIR}/.." ABSOLUTE)
get_filename_component(_obsharp_managed_project
  "${_obsharp_project_root}/src/OBSharp.Interop.Qt.runtime" ABSOLUTE)

if(NOT IS_DIRECTORY "${_obsharp_managed_project}")
  message(FATAL_ERROR
    "OBSharp: 未找到托管项目目录：${_obsharp_managed_project}")
endif()

if(NOT EXISTS "${_obsharp_project_root}/dotnet-tools.json")
  message(FATAL_ERROR
    "OBSharp: 未找到 dotnet-tools.json：${_obsharp_project_root}")
endif()

# 与生成器的 --native-name 一致：决定 shim 产物基名、CMake 目标名与原生库产物名
# （Windows 上是 <名字>.dll）。C# 侧 LibraryImport 的库名由生成器写出的符号清单决定。
set(OBSHARP_NATIVE_NAME "obsharp-qt-shim")

set(_obsharp_generated_root "${_obsharp_managed_project}/Generated")
set(_obsharp_native_output "${_obsharp_generated_root}")
set(_obsharp_type_define_output "${_obsharp_generated_root}/type_define")
set(_obsharp_native_method_output "${_obsharp_generated_root}/native_method")
set(_obsharp_managed_method_output "${_obsharp_generated_root}/managed_method")
set(_obsharp_constant_output "${_obsharp_generated_root}/constant")

# -----------------------------------------------------------------------------
# Qt 头文件目录
#
# 兼容四种布局：Windows/macOS 预编译包（<root>/include/QtCore/QtCore 或
# <root>/lib/QtCore.framework）、直接指向 include 的根、Linux 发行版的
# /usr/include/<multiarch>/qt6。macOS 是混合布局，include 与 framework 都要记录。
# -----------------------------------------------------------------------------

# 探测一个候选根目录，命中后写回 _obsharp_qt_include / _obsharp_qt_frameworks_dir
function(_obsharp_qt_probe_root _candidate)
  get_filename_component(_root "${_candidate}" ABSOLUTE)
  string(REGEX REPLACE "[/\\\\]+$" "" _root "${_root}")

  # framework 布局下 Qt6::Core 的头文件属性可能直接指向 <Module>.framework/Headers
  if(_root MATCHES "^(.*)/[A-Za-z0-9]+\\.framework(/Versions/[^/]+)?/Headers$")
    set(_root "${CMAKE_MATCH_1}")
  elseif(_root MATCHES "^(.*)/[A-Za-z0-9]+\\.framework$")
    set(_root "${CMAKE_MATCH_1}")
  endif()

  set(_probe_include "")
  set(_probe_frameworks_dir "")

  if(EXISTS "${_root}/QtCore/QtCore")
    set(_probe_include "${_root}")
  endif()
  if(EXISTS "${_root}/include/QtCore/QtCore")
    set(_probe_include "${_root}/include")
  endif()

  if(IS_DIRECTORY "${_root}/lib/QtCore.framework")
    set(_probe_frameworks_dir "${_root}/lib")
    if(NOT _probe_include AND IS_DIRECTORY "${_root}/include")
      set(_probe_include "${_root}/include")
    endif()
  elseif(IS_DIRECTORY "${_root}/QtCore.framework")
    set(_probe_frameworks_dir "${_root}")
  endif()

  if(_probe_include OR _probe_frameworks_dir)
    set(_obsharp_qt_include "${_probe_include}" PARENT_SCOPE)
    set(_obsharp_qt_frameworks_dir "${_probe_frameworks_dir}" PARENT_SCOPE)
    set(_obsharp_qt_resolved TRUE PARENT_SCOPE)
  endif()
endfunction()

# 某个模块的头文件目录；framework 布局下 Headers 可能是符号链接，逐个尝试真实目录
function(_obsharp_qt_module_dir _module _out_var)
  set(_module_name "Qt${_module}")
  set(_candidates "")

  if(_obsharp_qt_frameworks_dir)
    list(APPEND _candidates
      "${_obsharp_qt_frameworks_dir}/${_module_name}.framework/Headers"
      "${_obsharp_qt_frameworks_dir}/${_module_name}.framework/Versions/A/Headers"
      "${_obsharp_qt_frameworks_dir}/${_module_name}.framework/Versions/Current/Headers")
  endif()
  if(_obsharp_qt_include)
    list(APPEND _candidates "${_obsharp_qt_include}/${_module_name}")
  endif()

  foreach(_dir IN LISTS _candidates)
    if(EXISTS "${_dir}/${_module_name}")
      set("${_out_var}" "${_dir}" PARENT_SCOPE)
      return()
    endif()
  endforeach()

  set("${_out_var}" "" PARENT_SCOPE)
endfunction()

# 依次尝试：显式变量 → 上层给的根目录 → Qt6::Core 导入目标 → .deps 里已下载的 Qt
set(_obsharp_qt_include "")
set(_obsharp_qt_frameworks_dir "")
set(_obsharp_qt_resolved FALSE)

if(DEFINED OBSHARP_QT_INCLUDE_DIR AND NOT "${OBSHARP_QT_INCLUDE_DIR}" STREQUAL "")
  _obsharp_qt_probe_root("${OBSHARP_QT_INCLUDE_DIR}")
  if(NOT _obsharp_qt_resolved)
    message(FATAL_ERROR
      "OBSharp: OBSHARP_QT_INCLUDE_DIR 不是有效的 Qt 头文件目录：${OBSHARP_QT_INCLUDE_DIR}")
  endif()
else()
  set(_candidates "")
  if(DEFINED OBSHARP_QT_ROOT AND NOT "${OBSHARP_QT_ROOT}" STREQUAL "")
    list(APPEND _candidates "${OBSHARP_QT_ROOT}")
  endif()

  find_package(Qt6 QUIET COMPONENTS Core)
  if(TARGET Qt6::Core)
    get_target_property(_core_includes Qt6::Core INTERFACE_INCLUDE_DIRECTORIES)
    foreach(_dir IN LISTS _core_includes)
      if(NOT _dir MATCHES "^\\$<")
        list(APPEND _candidates "${_dir}" "${_dir}/..")
      endif()
    endforeach()

    get_target_property(_core_location Qt6::Core IMPORTED_LOCATION_RELEASE)
    if(_core_location MATCHES "^(.*)/QtCore\\.framework/")
      list(APPEND _candidates "${CMAKE_MATCH_1}")
    endif()
  endif()

  file(GLOB _deps_candidates LIST_DIRECTORIES TRUE
    "${_obsharp_project_root}/.deps/obs-deps-qt6-*")
  list(SORT _deps_candidates ORDER DESCENDING)
  list(APPEND _candidates ${_deps_candidates})

  foreach(_candidate IN LISTS _candidates)
    if("${_candidate}" STREQUAL "")
      continue()
    endif()
    _obsharp_qt_probe_root("${_candidate}")
    if(_obsharp_qt_resolved)
      break()
    endif()
  endforeach()
endif()

if(NOT _obsharp_qt_resolved)
  message(FATAL_ERROR
    "OBSharp: 未找到有效的 Qt 头文件目录。请设置 OBSHARP_QT_INCLUDE_DIR，"
    "或确认 obs-deps.cmake 已准备好 Qt。")
endif()

if(_obsharp_qt_include)
  get_filename_component(_obsharp_qt_include "${_obsharp_qt_include}" REALPATH)
endif()
if(_obsharp_qt_frameworks_dir)
  get_filename_component(_obsharp_qt_frameworks_dir "${_obsharp_qt_frameworks_dir}" REALPATH)
  message(STATUS "OBSharp: Qt framework 目录：${_obsharp_qt_frameworks_dir}")
else()
  message(STATUS "OBSharp: Qt 头文件目录：${_obsharp_qt_include}")
endif()

_obsharp_qt_module_dir("Core" _obsharp_qt_core_dir)
if(NOT _obsharp_qt_core_dir OR NOT EXISTS "${_obsharp_qt_core_dir}/QtCore")
  message(FATAL_ERROR
    "OBSharp: 未找到有效的 Qt 头文件目录。当前 include：'${_obsharp_qt_include}'，"
    "framework：'${_obsharp_qt_frameworks_dir}'")
endif()

# -----------------------------------------------------------------------------
# 待绑定的头文件
#
# 只取各模块的公共头文件：跳过私有实现、平台专属与 global 头，以及会 include
# <QtXxx/private/...> 的头。Linux 发行版里 D-Bus 生成的桥接头属于后者，而
# Windows/macOS 预编译包根本没有私有头——跳过之后三端生成的绑定才一致。
# -----------------------------------------------------------------------------

set(_obsharp_public_header_exclude
  "(_p|_impl|_win|_mac|_platform)\\.h$|^q.*global\\.h$|^q(t_)?(win|mac|darwin|ios|android|unix|bsd|freebsd|wasm|nx|platform).*\\.h$"
)

set(_obsharp_header_argument_lines "")
set(_obsharp_generated_modules "")

foreach(_module IN LISTS OBSHARP_QT_MODULES)
  _obsharp_qt_module_dir("${_module}" _module_dir)
  if(NOT _module_dir OR NOT EXISTS "${_module_dir}/Qt${_module}")
    message(WARNING "OBSharp: 跳过 Qt${_module}：找不到该模块的头文件目录。")
    continue()
  endif()

  file(GLOB _module_headers LIST_DIRECTORIES FALSE "${_module_dir}/*.h")
  list(SORT _module_headers)

  set(_public_headers "")
  set(_skipped_private_headers "")
  foreach(_header IN LISTS _module_headers)
    get_filename_component(_header_name "${_header}" NAME)
    if(_header_name MATCHES "${_obsharp_public_header_exclude}")
      continue()
    endif()

    file(READ "${_header}" _header_content)
    if(_header_content MATCHES "#[ \t]*include[ \t]*[<\"]Qt[A-Za-z0-9]*/private/")
      list(APPEND _skipped_private_headers "${_header_name}")
      continue()
    endif()

    list(APPEND _public_headers "${_header}")
  endforeach()

  if(_skipped_private_headers)
    message(STATUS "OBSharp: Qt${_module} 跳过依赖私有头文件的文件：${_skipped_private_headers}")
  endif()

  if(NOT _public_headers)
    message(WARNING "OBSharp: 跳过 Qt${_module}：没有可用的公共头文件。")
    continue()
  endif()

  list(APPEND _obsharp_generated_modules "${_module}")
  foreach(_header IN LISTS _public_headers)
    list(APPEND _obsharp_header_argument_lines "--header ${_header}")
  endforeach()
endforeach()

if(NOT _obsharp_generated_modules)
  message(FATAL_ERROR
    "OBSharp: 没有找到任何可生成的 Qt 模块。include：'${_obsharp_qt_include}'，"
    "framework：'${_obsharp_qt_frameworks_dir}'")
endif()

# -----------------------------------------------------------------------------
# 传给 libclang 的参数（`--` 之后的内容原样交给生成器）
# -----------------------------------------------------------------------------

if(CMAKE_CXX_EXTENSIONS)
  set(_obsharp_clang_standard "gnu++${CMAKE_CXX_STANDARD}")
else()
  set(_obsharp_clang_standard "c++${CMAKE_CXX_STANDARD}")
endif()

set(_obsharp_clang_arguments "-std=${_obsharp_clang_standard}")

if(_obsharp_qt_include)
  list(APPEND _obsharp_clang_arguments "-I" "${_obsharp_qt_include}")
endif()
if(_obsharp_qt_frameworks_dir)
  # framework 布局下 Qt 头文件以 <QtCore/...> 互相引用
  list(APPEND _obsharp_clang_arguments "-F" "${_obsharp_qt_frameworks_dir}")
endif()

if(DEFINED OBSHARP_CLANG_TARGET_TRIPLE AND NOT "${OBSHARP_CLANG_TARGET_TRIPLE}" STREQUAL "")
  list(APPEND _obsharp_clang_arguments "--target=${OBSHARP_CLANG_TARGET_TRIPLE}")
elseif(APPLE AND CMAKE_OSX_ARCHITECTURES STREQUAL "arm64")
  list(APPEND _obsharp_clang_arguments "--target=arm64-apple-darwin")
elseif(APPLE AND CMAKE_OSX_ARCHITECTURES STREQUAL "x86_64")
  list(APPEND _obsharp_clang_arguments "--target=x86_64-apple-darwin")
endif()

if(APPLE)
  find_program(_obsharp_xcrun xcrun)
  if(NOT _obsharp_xcrun)
    message(FATAL_ERROR "OBSharp: 找不到 xcrun，无法定位 macOS SDK。")
  endif()

  execute_process(
    COMMAND "${_obsharp_xcrun}" --sdk macosx --show-sdk-path
    RESULT_VARIABLE _xcrun_sdk_result
    OUTPUT_VARIABLE _obsharp_sdk_path
    ERROR_VARIABLE _xcrun_sdk_error
    OUTPUT_STRIP_TRAILING_WHITESPACE)
  if(NOT _xcrun_sdk_result EQUAL 0 OR "${_obsharp_sdk_path}" STREQUAL "")
    message(FATAL_ERROR "OBSharp: 无法通过 xcrun 定位 macOS SDK：${_xcrun_sdk_error}")
  endif()

  execute_process(
    COMMAND "${_obsharp_xcrun}" --sdk macosx clang -print-resource-dir
    RESULT_VARIABLE _xcrun_resource_result
    OUTPUT_VARIABLE _obsharp_clang_resource_dir
    ERROR_VARIABLE _xcrun_resource_error
    OUTPUT_STRIP_TRAILING_WHITESPACE)
  if(NOT _xcrun_resource_result EQUAL 0 OR "${_obsharp_clang_resource_dir}" STREQUAL "")
    message(FATAL_ERROR
      "OBSharp: 无法通过 xcrun 定位 Clang 资源头文件：${_xcrun_resource_error}")
  endif()

  list(APPEND _obsharp_clang_arguments
    "-isysroot" "${_obsharp_sdk_path}"
    "-resource-dir" "${_obsharp_clang_resource_dir}")

elseif(CMAKE_SYSTEM_NAME STREQUAL "Linux")
  find_program(_obsharp_clang clang)
  if(NOT _obsharp_clang)
    message(FATAL_ERROR "OBSharp: 找不到 clang，请先安装 Clang。")
  endif()

  execute_process(
    COMMAND "${_obsharp_clang}" -print-resource-dir
    RESULT_VARIABLE _clang_resource_result
    OUTPUT_VARIABLE _obsharp_clang_resource_dir
    ERROR_VARIABLE _clang_resource_error
    OUTPUT_STRIP_TRAILING_WHITESPACE)
  if(NOT _clang_resource_result EQUAL 0 OR "${_obsharp_clang_resource_dir}" STREQUAL "")
    message(FATAL_ERROR "OBSharp: 无法定位 Clang 资源头文件：${_clang_resource_error}")
  endif()

  list(APPEND _obsharp_clang_arguments "-resource-dir" "${_obsharp_clang_resource_dir}")

elseif(WIN32)
  # Clang 解析 MSVC STL 时需要 MSVC 兼容选项
  list(APPEND _obsharp_clang_arguments
    "-D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH"
    "-fms-compatibility"
    "-fms-extensions")

  # MSVC STL 头文件：优先取构建环境的 INCLUDE（Developer Command Prompt / Ninja 会设置），
  # 否则从 cl.exe 的位置反推 <MSVC_ROOT>/include
  set(_obsharp_msvc_include_dirs "")
  if(DEFINED ENV{INCLUDE} AND NOT "$ENV{INCLUDE}" STREQUAL "")
    file(TO_CMAKE_PATH "$ENV{INCLUDE}" _obsharp_msvc_include_dirs)
    list(FILTER _obsharp_msvc_include_dirs INCLUDE REGEX ".+")
  elseif(CMAKE_CXX_COMPILER_ID STREQUAL "MSVC")
    get_filename_component(_obsharp_msvc_compiler_dir "${CMAKE_CXX_COMPILER}" DIRECTORY)
    file(TO_CMAKE_PATH "${_obsharp_msvc_compiler_dir}" _obsharp_msvc_compiler_dir)
    if(_obsharp_msvc_compiler_dir MATCHES "^(.*)/bin/Host[^/]+/[^/]+$")
      list(APPEND _obsharp_msvc_include_dirs "${CMAKE_MATCH_1}/include")
    endif()
  endif()

  set(_obsharp_valid_msvc_include_dirs "")
  foreach(_include_dir IN LISTS _obsharp_msvc_include_dirs)
    if(IS_DIRECTORY "${_include_dir}")
      list(APPEND _obsharp_valid_msvc_include_dirs "${_include_dir}")
      list(APPEND _obsharp_clang_arguments "-isystem" "${_include_dir}")
    endif()
  endforeach()

  if(NOT _obsharp_valid_msvc_include_dirs)
    message(FATAL_ERROR
      "OBSharp: 无法定位 MSVC STL 头文件。请使用 MSVC 工具链配置 CMake，"
      "或在配置环境中提供 INCLUDE。")
  endif()

  # Windows SDK 版本：Visual Studio Generator 给的版本优先，其次 WindowsSDKVersion 环境变量
  set(_obsharp_windows_sdk_version "")
  if(DEFINED CMAKE_VS_WINDOWS_TARGET_PLATFORM_VERSION AND
     NOT "${CMAKE_VS_WINDOWS_TARGET_PLATFORM_VERSION}" STREQUAL "")
    set(_obsharp_windows_sdk_version "${CMAKE_VS_WINDOWS_TARGET_PLATFORM_VERSION}")
  elseif(DEFINED ENV{WindowsSDKVersion} AND NOT "$ENV{WindowsSDKVersion}" STREQUAL "")
    set(_obsharp_windows_sdk_version "$ENV{WindowsSDKVersion}")
  endif()
  string(REGEX REPLACE "[/\\\\]+$" "" _obsharp_windows_sdk_version "${_obsharp_windows_sdk_version}")

  # Windows SDK 根目录：显式配置 > 环境变量 > 注册表
  set(_obsharp_windows_sdk_root "")
  if(DEFINED OBSHARP_WINDOWS_SDK_ROOT AND NOT "${OBSHARP_WINDOWS_SDK_ROOT}" STREQUAL "")
    file(TO_CMAKE_PATH "${OBSHARP_WINDOWS_SDK_ROOT}" _obsharp_windows_sdk_root)
  elseif(DEFINED ENV{WindowsSdkDir} AND NOT "$ENV{WindowsSdkDir}" STREQUAL "")
    file(TO_CMAKE_PATH "$ENV{WindowsSdkDir}" _obsharp_windows_sdk_root)
  else()
    get_filename_component(_obsharp_windows_sdk_root
      "[HKEY_LOCAL_MACHINE\\SOFTWARE\\Microsoft\\Windows Kits\\Installed Roots;KitsRoot10]"
      REALPATH)
  endif()
  string(REGEX REPLACE "[/\\\\]+$" "" _obsharp_windows_sdk_root "${_obsharp_windows_sdk_root}")

  if(NOT _obsharp_windows_sdk_root OR NOT _obsharp_windows_sdk_version)
    message(FATAL_ERROR
      "OBSharp: 无法确定 Windows SDK。请确认已安装 Windows 10/11 SDK，"
      "且 CMake 能读取其安装注册表项。")
  endif()

  set(_obsharp_windows_sdk_include
    "${_obsharp_windows_sdk_root}/Include/${_obsharp_windows_sdk_version}")

  if(NOT IS_DIRECTORY "${_obsharp_windows_sdk_include}")
    set(_obsharp_windows_sdk_candidate
      "${_obsharp_windows_sdk_root}/Windows Kits/10/Include/${_obsharp_windows_sdk_version}")
    if(IS_DIRECTORY "${_obsharp_windows_sdk_candidate}")
      set(_obsharp_windows_sdk_root "${_obsharp_windows_sdk_root}/Windows Kits/10")
      set(_obsharp_windows_sdk_include "${_obsharp_windows_sdk_candidate}")
    endif()
  endif()

  foreach(_kit IN ITEMS ucrt shared um)
    if(NOT IS_DIRECTORY "${_obsharp_windows_sdk_include}/${_kit}")
      message(FATAL_ERROR
        "OBSharp: Windows SDK 缺少必要目录：${_obsharp_windows_sdk_include}/${_kit}")
    endif()
  endforeach()

  foreach(_kit IN ITEMS ucrt shared um winrt cppwinrt)
    if(IS_DIRECTORY "${_obsharp_windows_sdk_include}/${_kit}")
      list(APPEND _obsharp_clang_arguments "-isystem" "${_obsharp_windows_sdk_include}/${_kit}")
    endif()
  endforeach()
endif()

# -----------------------------------------------------------------------------
# 生成器命令与参数
# -----------------------------------------------------------------------------

# 默认用 dotnet-tools.json 固定的工具版本；`--` 分隔 dotnet 自身参数与工具参数
set(_obsharp_generator_command
  dotnet tool run OBSharp.Interop.NativeBindGenerator --)

# 联调生成器时可整条替换上面的命令（例如 `dotnet run --project <生成器项目> --`），
# 脚本随后照常追加 `qt`、生成器选项与 clang 参数，因此值里不要重复写子命令。
if(DEFINED ENV{OBSHARP_NATIVE_BIND_GENERATOR} AND
   NOT "$ENV{OBSHARP_NATIVE_BIND_GENERATOR}" STREQUAL "")
  separate_arguments(_obsharp_generator_command
    NATIVE_COMMAND "$ENV{OBSHARP_NATIVE_BIND_GENERATOR}")
  list(FILTER _obsharp_generator_command EXCLUDE REGEX "^$")
  if(NOT _obsharp_generator_command)
    message(FATAL_ERROR "OBSharp: OBSHARP_NATIVE_BIND_GENERATOR 为空或只含空白。")
  endif()
  message(STATUS
    "OBSharp: 生成器命令来自 OBSHARP_NATIVE_BIND_GENERATOR：${_obsharp_generator_command}")
endif()

# 每个选项一行：「--选项 值」；值含空格时由写响应文件的步骤统一加引号
set(_obsharp_generator_argument_lines
  "qt"
  # --trim-prefix 的 Arity 是 ZeroOrMore 且允许一次给多个值，会把后面的参数一并吃掉；
  # 响应文件里「--选项 值」独占一行，因此它后面紧跟的就是下一个选项（含路径），
  # 必须先把它排在路径参数之前，不能放在末尾。
  "--trim-prefix CppShim"
  "--namespace OBSharp.Interop.Qt"
  "--native-name ${OBSHARP_NATIVE_NAME}"
  "--native-output ${_obsharp_native_output}"
  "--type-define-output ${_obsharp_type_define_output}"
  "--native-method-output ${_obsharp_native_method_output}"
  "--managed-method-output ${_obsharp_managed_method_output}"
  "--constant-output ${_obsharp_constant_output}"
  "--return-string-marshaller OBSharp.Interop.Qt.NoFreeUTF8StringMarshaller"
  "--nullable-handle-marshaller OBSharp.Interop.Qt.NullableSafeHandleMarshaller")

# -----------------------------------------------------------------------------
# 响应文件
#
# 全部参数都写进 Generated/build.rsp，命令行只剩 `dotnet ... -- @build.rsp`：
# 头文件动辄数百个，直接展开成命令行会撞上 Windows 的进程命令行长度上限。
#
# 文件格式：一行一个参数；带值的选项与 --header 写成「--选项 值」一行。
# 生成器选项与全部 --header 之后单独一行 `--`，其后每行一个原样交给 clang 的参数。
# `--` 之前是生成器选项、之后是 clang 参数，所以 --header 必须排在 `--` 前面。
# 引号只做去壳、不做转义——反斜杠原样保留，Windows 路径因此照常书写；
# 参数内部不能有双引号，遇到直接报错。
# -----------------------------------------------------------------------------

# 把「--选项 值」里的值按响应文件规则加引号：含空白就只给值包双引号，选项名照旧。
set(_obsharp_rsp_text "")
foreach(_line IN LISTS _obsharp_generator_argument_lines
                       _obsharp_header_argument_lines)
  if(_line MATCHES "\"")
    message(FATAL_ERROR
      "OBSharp: 响应文件参数不能包含双引号（不支持转义）：'${_line}'")
  endif()

  if(_line MATCHES "[ \t]")
    string(REGEX REPLACE "^([^ \t]+)[ \t]+(.*)$" "\\1" _option "${_line}")
    string(REGEX REPLACE "^[^ \t]+[ \t]+" "" _value "${_line}")
    set(_obsharp_rsp_text "${_obsharp_rsp_text}${_option} \"${_value}\"\n")
  else()
    set(_obsharp_rsp_text "${_obsharp_rsp_text}${_line}\n")
  endif()
endforeach()

set(_obsharp_rsp_text "${_obsharp_rsp_text}--\n")
foreach(_argument IN LISTS _obsharp_clang_arguments)
  if(_argument MATCHES "\"")
    message(FATAL_ERROR
      "OBSharp: clang 参数不能包含双引号（不支持转义）：'${_argument}'")
  endif()
  if(_argument MATCHES "[ \t]")
    set(_obsharp_rsp_text "${_obsharp_rsp_text}\"${_argument}\"\n")
  else()
    set(_obsharp_rsp_text "${_obsharp_rsp_text}${_argument}\n")
  endif()
endforeach()

# Generated/ 完全由生成器掌管：配置期清空重建，免得换模块组合后残留旧产物被编译进去。
# 四个阶段目录由生成器自己创建。
if(OBSHARP_SOURCEGEN_NATIVE_ONLY)
  file(REMOVE_RECURSE "${_obsharp_native_output}")
else()
  file(REMOVE_RECURSE "${_obsharp_generated_root}")
endif()
file(MAKE_DIRECTORY "${_obsharp_native_output}")

set(_obsharp_response_file "${_obsharp_generated_root}/build.rsp")
file(WRITE "${_obsharp_response_file}" "${_obsharp_rsp_text}")

# -----------------------------------------------------------------------------
# 调用生成器
# -----------------------------------------------------------------------------

# 生成器按 UTF-8 写进度与诊断，而都没指定编码时 CMake 只能按 ANSI（Windows 上是
# GB18030）解码捕获到的输出，日志因此乱码。这里把 UTF-8 作为可选参数交给
# execute_process（CMake 3.20 起支持），再把这批文本用 message 输出。
set(_obsharp_encoding_argument "")
if(CMAKE_VERSION VERSION_GREATER_EQUAL 3.20)
  list(APPEND _obsharp_encoding_argument ENCODING UTF8)
endif()

message(STATUS "OBSharp: 正在生成 Qt 绑定（模块：${_obsharp_generated_modules}）")

execute_process(
  COMMAND ${_obsharp_generator_command} "@${_obsharp_response_file}"
  WORKING_DIRECTORY "${_obsharp_project_root}"
  RESULT_VARIABLE _obsharp_generator_result
  OUTPUT_VARIABLE _obsharp_generator_output
  ERROR_VARIABLE _obsharp_generator_output
  ${_obsharp_encoding_argument})

if(_obsharp_generator_output)
  message(STATUS "OBSharp: 生成器输出：\n${_obsharp_generator_output}")
endif()

if(NOT _obsharp_generator_result EQUAL 0)
  message(FATAL_ERROR
    "OBSharp: NativeBindGenerator 生成失败，退出码：${_obsharp_generator_result}。"
    " 响应文件保留在：${_obsharp_response_file}")
endif()

# -----------------------------------------------------------------------------
# 校验生成器产物
# -----------------------------------------------------------------------------

set(_obsharp_pch_header "${_obsharp_native_output}/${OBSHARP_NATIVE_NAME}.pch.h")
set(_obsharp_native_manifest "${_obsharp_native_output}/${OBSHARP_NATIVE_NAME}.cmake")

if(NOT EXISTS "${_obsharp_pch_header}")
  message(FATAL_ERROR "OBSharp: 生成器没有输出预编译头：${_obsharp_pch_header}")
endif()

# 共享库清单：每个共享库一个 add_library，源文件与 include 目录都写在里面，
# 并导出 <名字大写>_LIBRARIES 列表；CMakeLists.txt 只需在其基础上补 Qt 依赖与编译选项。
if(NOT EXISTS "${_obsharp_native_manifest}")
  message(FATAL_ERROR "OBSharp: 生成器没有输出共享库清单：${_obsharp_native_manifest}")
endif()

message(STATUS "OBSharp: 预编译头：${_obsharp_pch_header}")
message(STATUS "OBSharp: 共享库清单：${_obsharp_native_manifest}")

# -----------------------------------------------------------------------------
# 交给 CMakeLists.txt 的清单
# -----------------------------------------------------------------------------

set(_obsharp_manifest_content "set(OBSHARP_QT_GENERATED_MODULES\n")
foreach(_module IN LISTS _obsharp_generated_modules)
  string(APPEND _obsharp_manifest_content "  ${_module}\n")
endforeach()
string(APPEND _obsharp_manifest_content ")\n\n")

# 清单里显式库列表的变量名：生成器按「目标名转大写、非字母数字替换为下划线，再拼
# _LIBRARIES」写出（CMake 目标名允许点号，变量名不允许），这里用同一规则复算，
# 交给 CMakeLists.txt 按变量名取出目标列表，不必在两边各硬编码一份。
string(TOUPPER "${OBSHARP_NATIVE_NAME}" _obsharp_native_name_upper)
string(REGEX REPLACE "[^A-Z0-9_]" "_" _obsharp_native_name_upper "${_obsharp_native_name_upper}")
set(OBSHARP_NATIVE_LIBRARIES_VARIABLE "${_obsharp_native_name_upper}_LIBRARIES")

string(APPEND _obsharp_manifest_content
  "set(OBSHARP_QT_PCH_HEADER\n  \"${_obsharp_pch_header}\")\n\n"
  "set(OBSHARP_NATIVE_MANIFEST\n  \"${_obsharp_native_manifest}\")\n\n"
  "set(OBSHARP_NATIVE_NAME\n  \"${OBSHARP_NATIVE_NAME}\")\n\n"
  "set(OBSHARP_NATIVE_LIBRARIES_VARIABLE\n  \"${OBSHARP_NATIVE_LIBRARIES_VARIABLE}\")\n")

file(WRITE
  "${_obsharp_native_output}/generated-modules.cmake"
  "${_obsharp_manifest_content}")

if(NOT OBSHARP_SOURCEGEN_NATIVE_ONLY)
  message(STATUS
    "OBSharp: 托管绑定输出：${_obsharp_type_define_output}、${_obsharp_native_method_output}、"
    "${_obsharp_managed_method_output}、${_obsharp_constant_output}")
endif()
message(STATUS "OBSharp: 非托管绑定输出：${_obsharp_native_output}")
