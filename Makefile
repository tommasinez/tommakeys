PREFIX ?= /usr/local
CFLAGS ?= -O2
FRAMEWORKS = -framework AppKit -framework ApplicationServices -framework CoreAudio -framework IOKit

tommakeys: tommakeys.m
	$(CC) $(CFLAGS) -Wall -Wextra -fobjc-arc -o $@ $< $(FRAMEWORKS)

install: tommakeys
	install -d $(PREFIX)/bin
	install -m 755 tommakeys $(PREFIX)/bin/tommakeys

clean:
	rm -f tommakeys

.PHONY: install clean
