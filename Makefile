PREFIX ?= /usr/local
CFLAGS ?= -O2
TARGET = arm64-apple-macos14.0
FRAMEWORKS = -framework AppKit -framework ApplicationServices -framework CoreAudio -framework IOKit

tommakeys: tommakeys.o Banner.swift $(wildcard stub/*/*.tbd)
	swiftc -O -swift-version 5 -parse-as-library -target $(TARGET) -module-cache-path .build -F stub \
		-Xlinker -weak_framework -Xlinker SystemBannerUI $(FRAMEWORKS) -o $@ Banner.swift tommakeys.o

tommakeys.o: tommakeys.m
	$(CC) $(CFLAGS) -target $(TARGET) -Wall -Wextra -fobjc-arc -c -o $@ $<

install: tommakeys
	install -d $(PREFIX)/bin
	install -m 755 tommakeys $(PREFIX)/bin/tommakeys

clean:
	rm -rf tommakeys tommakeys.o .build

.PHONY: install clean
