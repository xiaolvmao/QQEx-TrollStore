# Makefile for QQEx.dylib — build with Theos on Linux/macOS (GitHub Actions)

TARGET := iphone:clang:16.5:15.0
ARCHS := arm64
DEBUG := 0

include $(THEOS)/makefiles/common.mk

LIBRARY_NAME = QQEx
QQEx_FILES = Tweak.m
QQEx_CFLAGS = -fobjc-arc -Wno-error -Wno-undeclared-selector -Wno-unused-parameter -Wno-unused-function -Wno-enum-conversion
QQEx_FRAMEWORKS = Foundation UIKit

include $(THEOS_MAKE_PATH)/library.mk
