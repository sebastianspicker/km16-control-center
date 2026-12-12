cmake_minimum_required(VERSION 3.16)
project(km16_custom_firmware_scaffold VERSION 0.1.0 LANGUAGES C)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_C_EXTENSIONS OFF)

# One list for the host library and the Cortex-M3 check below.
set(KM16_CORE_NAMES board_profile debounce encoder led_pwm uart_frame)
set(KM16_CORE_SOURCES)
foreach(name IN LISTS KM16_CORE_NAMES)
    list(APPEND KM16_CORE_SOURCES src/${name}.c)
endforeach()
add_library(km16_core STATIC ${KM16_CORE_SOURCES})
target_include_directories(km16_core PUBLIC include)

if(CMAKE_C_COMPILER_ID MATCHES "Clang|GNU")
    target_compile_options(km16_core PRIVATE -Wall -Wextra -Wpedantic -Werror)
endif()

add_executable(km16_custom_demo examples/simulated_demo.c)
target_link_libraries(km16_custom_demo PRIVATE km16_core)

find_program(KM16_CLANG_EXECUTABLE NAMES clang)
if(KM16_CLANG_EXECUTABLE)
    set(KM16_CORTEX_OBJECT_DIR "${CMAKE_CURRENT_BINARY_DIR}/cortex-m3")
    set(KM16_CORTEX_FLAGS
        --target=arm-none-eabi -mcpu=cortex-m3 -mthumb -std=c11
        -ffreestanding -fno-builtin -Wall -Wextra -Wpedantic -Werror
        -I${CMAKE_CURRENT_SOURCE_DIR}/include
    )
    set(KM16_CORTEX_COMMANDS)
    foreach(name IN LISTS KM16_CORE_NAMES)
        list(APPEND KM16_CORTEX_COMMANDS COMMAND ${KM16_CLANG_EXECUTABLE} ${KM16_CORTEX_FLAGS}
            -c ${CMAKE_CURRENT_SOURCE_DIR}/src/${name}.c -o ${KM16_CORTEX_OBJECT_DIR}/${name}.o)
    endforeach()
    add_custom_target(cortex-m3-objects
        COMMAND ${CMAKE_COMMAND} -E make_directory "${KM16_CORTEX_OBJECT_DIR}"
        ${KM16_CORTEX_COMMANDS}
        COMMENT "Compile portable core objects for ARM Cortex-M3 (no link or firmware image)"
        VERBATIM
    )
endif()
