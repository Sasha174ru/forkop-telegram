#!/bin/sh
set -eu

addon_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
forkop_version=2.0.0
core_tag=v1.14.4-r1
with_forkop=0
replace=0
stage=''

die() { printf '%s\n' "$*" >&2; exit 1; }

while [ "$#" -gt 0 ]; do
	case $1 in
		--with-forkop) with_forkop=1 ;;
		--replace) replace=1 ;;
		--stage) shift; [ "$#" -gt 0 ] && [ -n "$1" ] || die 'Укажите каталог после --stage.'; stage=$1 ;;
		--help)
			printf '%s\n' 'sh forkop-telegram/install.sh [--with-forkop] [--replace]' '  --with-forkop  Установить Forkop 2.0.0, если его ещё нет.' '  --replace      Заменить файлы бота, сохранив предыдущие версии.'
			exit 0 ;;
		*) die "Неизвестный параметр: $1" ;;
	esac
	shift
done

copy_payload() {
	root=$1
	for file in etc/init.d/forkop-telegram usr/libexec/forkop-telegram.uc; do
		case $file in etc/*) permissions=0755 ;; *) permissions=0700 ;; esac
		target=$root/$file
		mkdir -p "$(dirname -- "$target")"
		temp=$(mktemp "$target.XXXXXX")
		if ! cp "$addon_dir/files/$file" "$temp" || ! chmod "$permissions" "$temp" || ! mv -f "$temp" "$target"; then
			rm -f "$temp"
			die "Не удалось записать $target"
		fi
	done
}

if [ -n "$stage" ]; then
	[ "$with_forkop" = 0 ] && [ "$replace" = 0 ] || die '--stage используется отдельно.'
	[ ! -e "$stage" ] || die 'Каталог для --stage уже существует.'
	mkdir -m 0700 -p "$stage"
	copy_payload "$stage"
	exit 0
fi

[ "$(id -u)" = 0 ] && [ -r /etc/openwrt_release ] || die 'Запустите установку от root на OpenWrt.'
for file in etc/init.d/forkop-telegram usr/libexec/forkop-telegram.uc; do
	if [ -e "/$file" ] && ! cmp -s "/$file" "$addon_dir/files/$file" && [ "$replace" = 0 ]; then
		die 'Бот уже установлен. Для замены с резервной копией используйте --replace.'
	fi
done

if ! command -v forkop >/dev/null 2>&1; then
	[ "$with_forkop" = 1 ] || die 'Сначала установите Forkop 2.0.0 или добавьте --with-forkop.'
	FORKOP_DOWNLOAD_URL='' FORKOP_RELEASE_REF="$forkop_version" FORKOP_CORE_RELEASE_REF="$core_tag" \
		sh "$addon_dir/../install.sh" --lang ru
fi
installed=$(forkop get_system_info | jsonfilter -e '@.forkop_version')
[ "$installed" = "$forkop_version" ] || die "Эта сборка бота рассчитана на Forkop $forkop_version. Обнаружен $installed."

if ! command -v curl >/dev/null 2>&1 || ! command -v qrencode >/dev/null 2>&1; then
	if command -v apk >/dev/null 2>&1; then
		apk --no-cache add curl qrencode
	elif command -v opkg >/dev/null 2>&1; then
		opkg update
		opkg install curl qrencode
	else
		die 'Установите зависимости curl и qrencode.'
	fi
fi

mkdir -p /etc/forkop-telegram
chmod 0700 /etc/forkop-telegram
if [ "$replace" = 1 ]; then
	backup=$(mktemp -d /etc/forkop-telegram/files-before-update.XXXXXX)
	for file in etc/init.d/forkop-telegram usr/libexec/forkop-telegram.uc; do
		if [ -f "/$file" ]; then cp -p "/$file" "$backup/$(basename -- "$file")"; fi
	done
	printf 'Предыдущие файлы: %s\n' "$backup"
fi
copy_payload ''
printf '%s\n' 'Файлы Telegram-бота установлены. Настройте token и owner по инструкции в README.md. Служба запускается отдельно.'
