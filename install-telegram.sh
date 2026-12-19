#!/bin/sh
set -eu

release=2.0.0-telegram.4
sha256=85848fc72fcf13d410e35d67903e9316b07c33dd8ce58efecfd4db949a12de64
name="forkop-$release"
url="https://github.com/Sasha174ru/forkop-telegram/releases/download/$release/$name.tar.gz"
check=0
replace=0

die() {
	printf '%s\n' "$*" >&2
	exit 1
}

while [ "$#" -gt 0 ]; do
	case $1 in
		--check) check=1 ;;
		--replace) replace=1 ;;
		--help|-h)
			printf '%s\n' 'sh install-telegram.sh [--check | --replace]' \
				'  --check    Проверить скачивание и распаковку без установки.' \
				'  --replace  Обновить существующего бота, сохранив копию прежних файлов.'
			exit 0 ;;
		*) die "Неизвестный параметр: $1" ;;
	esac
	shift
done

[ "$check" = 0 ] || [ "$replace" = 0 ] || die 'Используйте --check отдельно.'
if [ "$check" = 0 ]; then
	[ "$(id -u)" = 0 ] && [ -r /etc/openwrt_release ] ||
		die 'Запустите установку от root на OpenWrt.'
	if ! command -v curl >/dev/null 2>&1; then
		if command -v apk >/dev/null 2>&1; then
			apk --no-cache add curl ca-bundle
		elif command -v opkg >/dev/null 2>&1; then
			opkg update
			opkg install curl ca-bundle
		else
			die 'Для скачивания из GitHub требуется curl.'
		fi
	fi
fi

work=$(mktemp -d /tmp/forkop-telegram-install.XXXXXX)
trap 'rm -rf "$work"' EXIT
trap 'exit 130' HUP INT TERM
archive="$work/$name.tar.gz"
if command -v curl >/dev/null 2>&1; then
	curl -fL --connect-timeout 15 --max-time 90 --retry 2 -o "$archive" "$url"
else
	wget -T 20 -O "$archive" "$url"
fi
printf '%s  %s\n' "$sha256" "$archive" | sha256sum -c - || die 'Контрольная сумма архива не совпала.'
tar -xzf "$archive" -C "$work"

installer="$work/$name/forkop-telegram/install.sh"
if [ "$check" = 1 ]; then
	sh -n "$work/$name/install.sh"
	sh "$installer" --stage "$work/payload"
	test -x "$work/payload/etc/init.d/forkop-telegram"
	test -x "$work/payload/usr/libexec/forkop-telegram.uc"
	printf '%s\n' "Архив $release проверен. Установка не запускалась."
elif [ "$replace" = 1 ]; then
	sh "$installer" --with-forkop --replace
else
	sh "$installer" --with-forkop
fi
