cmake_minimum_required(VERSION 3.20)

# 本文件由 msbuild 直接当作顶层工程配置（-S 指向本目录）。

project(obsharp-qt-shim LANGUAGES CXX)

# 与生成器的 clang 参数一致：C++20。
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# 原生生成物根目录：msbuild 把全部 native shim 源、PCH、清单写到中间目录的 unmanaged 子目录，
# 并通过 -DOBSHARP_GENERATED_ROOT 传入；这里据此定位 generated-modules.cmake 与全部 shim 源、头文件。

if(NOT DEFINED OBSHARP_GENERATED_ROOT OR "${OBSHARP_GENERATED_ROOT}" STREQUAL "")
    set(OBSHARP_GENERATED_ROOT "${CMAKE_CURRENT_LIST_DIR}/Generated")
endif()
file(TO_CMAKE_PATH "${OBSHARP_GENERATED_ROOT}" OBSHARP_GENERATED_ROOT)
string(REGEX REPLACE "[/\\\\]+$" "" OBSHARP_GENERATED_ROOT "${OBSHARP_GENERATED_ROOT}")

if(NOT EXISTS "${OBSHARP_GENERATED_ROOT}/generated-modules.cmake")
    message(FATAL_ERROR
        "Missing generated Qt sources: ${OBSHARP_GENERATED_ROOT}/generated-modules.cmake"
        " - 先生成绑定：msbuild 的 GenerateQtBindings 目标。")
endif()
option(OBSHARP_NATIVE_PRECOMPILE_HEADERS
    "为 Qt 绑定启用预编译头（显著加快数百个翻译单元的编译）" ON)

# 模块清单、预编译头路径与共享库清单路径都由 msbuild 的 __WriteQtGeneratedModules
# 写入 generated-modules.cmake，本文件不再自行猜测产物名。
include("${OBSHARP_GENERATED_ROOT}/generated-modules.cmake")

if(OBSHARP_NATIVE_PRECOMPILE_HEADERS AND
   NOT EXISTS "${OBSHARP_QT_PCH_HEADER}")
    message(FATAL_ERROR
        "Missing generated Qt precompiled header: ${OBSHARP_QT_PCH_HEADER}")
endif()

# 共享库清单由生成器自己写出：每个库一个 add_library，源文件列表已经写在
# 清单里。单个 PE 的导出表上限为 65535 项，导出数超过上限时生成器会自动
# 拆成多个库并落到不同的清单条目，因此本文件不能再按目录 GLOB 收集源文件，
# 否则每个库都会把全部源码编译一遍。
if(NOT EXISTS "${OBSHARP_NATIVE_MANIFEST}")
    message(FATAL_ERROR
        "Missing generated native library manifest: ${OBSHARP_NATIVE_MANIFEST}")
endif()

# Qt6 路径由 msbuild 通过 -DCMAKE_PREFIX_PATH 传入（RestoreObsDeps 解压好的 SDK）
find_package(Qt6 REQUIRED COMPONENTS ${OBSHARP_QT_GENERATED_MODULES})

set(qt_targets)
foreach(module IN LISTS OBSHARP_QT_GENERATED_MODULES)
    list(APPEND qt_targets "Qt6::${module}")
endforeach()

if(Designer IN_LIST OBSHARP_QT_GENERATED_MODULES)
    if(APPLE)
        find_package(Qt6DesignerComponentsPrivate REQUIRED)
        list(APPEND qt_targets Qt6::DesignerComponentsPrivate)
    elseif(WIN32)
        # HINTS 确保优先在我们下载的 .deps 目录里找
        find_library(OBSHARP_QT_DESIGNER_COMPONENTS_LIBRARY
            NAMES Qt6DesignerComponents
            HINTS ${CMAKE_PREFIX_PATH}
            PATH_SUFFIXES lib bin
            REQUIRED
        )
        list(APPEND qt_targets "${OBSHARP_QT_DESIGNER_COMPONENTS_LIBRARY}")
    else()
        # Linux 发行版：qt6-tools-dev 提供 Qt6DesignerComponentsPrivate 的
        # CMake 配置包（同时依赖 libqt6designercomponents6 提供 .so.6）。
        # 优先使用导入目标，因为 Qt6 的私有目标会带上必要的编译定义。
        find_package(Qt6DesignerComponentsPrivate QUIET)
        if(TARGET Qt6::DesignerComponentsPrivate)
            list(APPEND qt_targets Qt6::DesignerComponentsPrivate)
        else()
            find_file(OBSHARP_QT_DESIGNER_COMPONENTS_LIBRARY
                NAMES libQt6DesignerComponents.so.6
                HINTS ${CMAKE_PREFIX_PATH}
                PATH_SUFFIXES "lib/${CMAKE_LIBRARY_ARCHITECTURE}" lib64 lib
                REQUIRED
            )
            list(APPEND qt_targets "${OBSHARP_QT_DESIGNER_COMPONENTS_LIBRARY}")
        endif()
    endif()
endif()

file(GLOB OBSHARP_QT_GENERATED_HEADERS CONFIGURE_DEPENDS
    "${OBSHARP_GENERATED_ROOT}/*.h"
    "${OBSHARP_GENERATED_ROOT}/*.hpp"
)

# 手写的原生扩展：生成器只产出导出表，像 QString<->string 这类跨边界复制需要
# 补几个导出。它们与 shim 源文件一起编译进同一个库，因此必须能拿到 Generated/
# 里的 shim 头文件（句柄声明）与转换头。
set(OBSHARP_NATIVE_EXTRA_SOURCES
    "${CMAKE_CURRENT_LIST_DIR}/QStringUtf16Bridge.cpp")

# 清单只负责建库（源文件、include 目录与 OUTPUT_NAME），并把目标名写进
# set(<目标名转大写>_LIBRARIES)；这里按清单声明的顺序统一补上 Qt 依赖、编译选项与
# 预编译头。不硬编码库名：导出数超过 65535 时生成器会拆出 `<目标名>.<序号>` 之类的
# 后续库，名字随清单内容变化，因此变量名也由 code-gen 按同一个规则算出来传进来。
#
# 产物名（OUTPUT_NAME）由生成器按 --native-name 写进清单，它同时是 C# 侧
# LibraryImport 的库名；本文件不设置 OUTPUT_NAME，只校验前后一致（见下）。
include("${OBSHARP_NATIVE_MANIFEST}")

set(OBSHARP_NATIVE_LIBRARIES
    ${${OBSHARP_NATIVE_LIBRARIES_VARIABLE}})

if(NOT OBSHARP_NATIVE_LIBRARIES)
    message(FATAL_ERROR
        "No native libraries defined by ${OBSHARP_NATIVE_MANIFEST} "
        "(${OBSHARP_NATIVE_LIBRARIES_VARIABLE} is empty)")
endif()

foreach(library IN LISTS OBSHARP_NATIVE_LIBRARIES)
    # 清单写出的 OUTPUT_NAME 就是该库的产物文件名（Windows 上是 <名字>.dll），
    # 也正是 C# 侧 LibraryImport 用的库名。生成器的 --native-name 同时决定目标名与产物名，
    # 这里只校验「清单与 code-gen、托管侧」三处用的是同一个名字，不自行覆盖：
    #   多库拆分时后续目标形如 <名字>.<序号>。
    get_target_property(library_output_name ${library} OUTPUT_NAME)
    if(NOT "${library_output_name}" STREQUAL "${OBSHARP_NATIVE_NAME}" AND
       NOT "${library_output_name}" MATCHES "^${OBSHARP_NATIVE_NAME}\\.[0-9]+$")
        message(FATAL_ERROR
            "Native library ${library} outputs \"${library_output_name}\", "
            "which does not match native name \"${OBSHARP_NATIVE_NAME}\". "
            "Regenerate the Qt bindings from the project root before building.")
    endif()

    target_compile_features(${library} PRIVATE cxx_std_20)
    target_sources(${library} PRIVATE ${OBSHARP_QT_GENERATED_HEADERS})
    target_sources(${library} PRIVATE ${OBSHARP_NATIVE_EXTRA_SOURCES})
    target_include_directories(${library} PRIVATE
        "${OBSHARP_GENERATED_ROOT}")
    set_target_properties(${library} PROPERTIES
        CXX_EXTENSIONS OFF
    )

    # MSVC 专属选项：
    # /bigobj —— 生成的绑定源码符号与节数极多，超出 COFF 默认限制；
    # /utf-8 —— 源码与执行字符集统一为 UTF-8，Qt 头文件中的非 ASCII 字面量不至告警或乱码；
    # /MP —— 生成的绑定源码按规模拆成多个翻译单元，且都要解析体积很大的公共头文件，
    #        必须并行编译，否则单个库要编译数小时。
    if(MSVC)
        target_compile_options(${library} PRIVATE
            /bigobj
            /utf-8
            /MP
        )
    endif()

    target_link_libraries(${library} PRIVATE ${qt_targets})

    # 预编译头：生成器写入每个翻译单元（.cpp）的 include 前缀完全相同
    # （数百个 Qt 公共头文件），用 PCH 让所有翻译单元复用同一次解析结果。
    # 在 Windows CI（4 vCPU）上，933 个 TU 的编译耗时从约 66 分钟降到
    # 分钟级；没有 PCH 时每个 TU 都要重新解析全部 Qt 头文件。
    if(OBSHARP_NATIVE_PRECOMPILE_HEADERS)
        target_precompile_headers(${library} PRIVATE
            "${OBSHARP_QT_PCH_HEADER}")
    endif()
endforeach()

install(TARGETS ${OBSHARP_NATIVE_LIBRARIES}
    RUNTIME DESTINATION .
    LIBRARY DESTINATION .
    ARCHIVE DESTINATION lib
)
