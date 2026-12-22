cmake_minimum_required(VERSION 3.16)
project(im4 CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

add_library(im4 src/document.cpp src/palette.cpp src/raster.cpp src/txt.cpp)
target_include_directories(im4 PUBLIC include)
target_compile_options(im4 PRIVATE -Wall -Wextra -fno-exceptions)

add_executable(im4dump tools/im4dump.cpp)
target_link_libraries(im4dump im4)
