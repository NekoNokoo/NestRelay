# Nest Relay — сторонние компоненты

В beta.1 (7) проверка распакованного ZIP через scripts/verify-beta.sh подтвердила наличие и побайтное совпадение LICENSE-v2fly и [Go-Stdlib-LICENSE.txt](../Resources/Go-Stdlib-LICENSE.txt). Общий перечень ниже получен при инвентаризации предыдущей сборки.

Проверена локальная сборка macOS arm64 0.5.0 (6), SHA-256 файла `build/Relay-arm64.zip` — `afe0eab91d81cd021f2efadbfd9fdf19b00273ffab85570c2f4fa4dba5ed51bc`. Бинарники Xray и RelayAWG в ZIP и приложении совпали побайтно. Содержимое перечисленных ниже ресурсов, кроме отсутствующего в этой сборке LICENSE-v2fly, совпало с файлами проекта или исходного архива Xray. Пути ресурсов даны относительно `Relay.app/Contents/Resources`.

## Что входит в поставку

| Компонент и источник | Файл или уведомление | Что проверено |
| --- | --- | --- |
| [Xray-core v26.11.9](https://github.com/XTLS/Xray-core/tree/v26.11.9) | `Xray-LICENSE`, MPL 2.0 | Отдельный процесс `Contents/MacOS/xray`, Go 1.27.3. [Скрипт](../scripts/engine.sh) фиксирует SHA-256 [архива](https://github.com/XTLS/Xray-core/releases/tag/v26.11.9). |
| Базы из того же архива | `geoip.dat`, `geosite.dat` | Отдельных уведомлений для данных в ZIP нет. Происхождение конкретных записей требует сверки с [GeoIP](https://github.com/v2fly/geoip) и [domain-list-community](https://github.com/v2fly/domain-list-community). |
| [Адаптер RelayAWG](../Tools/RelayAWG/go.mod), Go 1.26.1 | [Go-Licenses.txt](../Resources/Go-Licenses.txt) | Все восемь пар «модуль и версия» из бинарника присутствуют. Wintun указан в go.mod, в метаданных darwin/arm64 его нет. |
| [JetBrains Mono](https://github.com/JetBrains/JetBrainsMono) и [Manrope](https://github.com/sharanda/manrope) | [OFL-JetBrainsMono.txt](../Resources/OFL-JetBrainsMono.txt), [OFL-Manrope.txt](../Resources/OFL-Manrope.txt) | Оба вариативных TTF и оба текста SIL OFL 1.1 включены. |
| [UnRKN/ru-blocklist](https://github.com/UnRKN/ru-blocklist), снимок 17.12.2026 | `RegionalBasic.txt`, `RegionalExtended.txt` | [LICENSE-v2fly](../Resources/LICENSE-v2fly) содержит MIT с указанием V2Ray. В 0.5.0 (6) этот файл остался в репозитории. Для beta.1 добавлена [проверка наличия файла](../scripts/verify-beta.sh). |

### Модули RelayAWG

По текстам в Go-Licenses.txt распределение следующее.

- MIT — [amneziawg-go/v3](https://github.com/amnezia-vpn/amneziawg-go) v3.1.20261116 и [go-socks5](https://github.com/things-go/go-socks5) v0.1.4.
- Apache 2.0 — [btree](https://github.com/google/btree) v1.1.3 и [gVisor](https://github.com/google/gvisor) v0.0.0-20231202080848-1f7806d17489.
- BSD с тремя условиями и дополнительный текст о патентах — [x/crypto](https://github.com/golang/crypto) v0.42.0, [x/net](https://github.com/golang/net) v0.44.0, [x/sys](https://github.com/golang/sys) v0.36.0 и [x/time](https://github.com/golang/time) v0.9.0.

## Лицензия исходного кода

Собственный код Nest Relay опубликован по [MIT](../LICENSE). В Git не включены бинарники Xray и базы geoip.dat и geosite.dat. Их извлекает скрипт сборки. Для списков доменов [файл лицензии источника](https://github.com/UnRKN/ru-blocklist/blob/main/LICENSE-v2fly) совпал с копией в Resources по Git blob ID `1f086538ba3a1d26f46ec44cfda12c2a0c4753a6`.

## Образ Nest Relay 0.5.0-beta.1

В каталоге Licenses на образе находятся уведомления для 42 модулей из метаданных Xray, полученные из корня соответствующих версий модулей. Контрольные суммы модулей проверены по данным встроенного бинарника. Тексты для стандартной библиотеки Go, адаптера, шрифтов и списков продублированы из ресурсов приложения.

Базы поставляются без изменений из архива Xray. [Сценарий Xray](https://github.com/XTLS/Xray-core/blob/v26.11.9/.github/workflows/scheduled-assets-update.yml) указывает [XTLS/Xray-rules-dat](https://github.com/XTLS/Xray-rules-dat), наборы geoip-lite и geosite. В образ включены ссылки на исходные данные, уведомление IPinfo Lite, файлы LICENSE, LICENSE-GeoSite и LICENSE-GeoSite-inherit проекта поставщика и хеши обеих баз. Дата снимка отдельных записей неизвестна. Эта опись не заменяет независимый правовой аудит.

## Повторная проверка

Из корня проекта после сборки проверить имена в ZIP, версии модулей и совпадение уведомлений с исходниками.

```sh
unzip -Z1 build/Relay-arm64.zip | grep '/Contents/Resources/'
go version -m build/Relay.app/Contents/MacOS/RelayAWG
go version -m build/Relay.app/Contents/MacOS/xray
for name in LICENSE-v2fly Go-Licenses.txt OFL-JetBrainsMono.txt OFL-Manrope.txt; do
  unzip -p build/Relay-arm64.zip "Relay.app/Contents/Resources/$name" | cmp - "Resources/$name" || exit 1
done
unzip -p build/Relay-arm64.zip Relay.app/Contents/Resources/Xray-LICENSE | cmp - .cache/LICENSE
```

<details>
<summary>42 зависимости Xray по записям dep из go version -m для сборки 0.5.0 (6)</summary>

```text
github.com/apernet/quic-go v0.61.1-0.20260806010916-184d081eef3e
github.com/ghodss/yaml v1.0.1-0.20220118164431-d8423dcdf344
github.com/google/gopacket v1.1.19
github.com/google/uuid v1.6.0
github.com/gorilla/websocket v1.5.3
github.com/huin/goupnp v1.2.0
github.com/jackpal/go-nat-pmp v1.0.2
github.com/juju/ratelimit v1.0.2
github.com/klauspost/compress v1.20.1
github.com/klauspost/cpuid/v2 v2.4.2
github.com/koron/go-ssdp v0.0.4
github.com/libp2p/go-nat v1.0.1-0.20250821073202-01afc089f138
github.com/libp2p/go-netroute v0.2.1
github.com/miekg/dns v1.1.73
github.com/molecule-man/go-brrr v1.2.0
github.com/pelletier/go-toml v1.9.5
github.com/pion/dtls/v3 v3.1.5
github.com/pion/logging v0.2.4
github.com/pion/stun/v3 v3.1.7
github.com/pion/transport/v4 v4.1.0
github.com/pires/go-proxyproto v0.16.0
github.com/quic-go/qpack v0.6.0
github.com/refraction-networking/utls v1.8.3-0.20261108164504-a13c59ffe98b
github.com/robfig/cron/v3 v3.0.1
github.com/wlynxg/anet v0.0.5
github.com/xtls/reality v0.0.0-20261108101329-4bb46b2afd8b
github.com/yuin/gopher-lua v1.1.2
go4.org/netipx v0.0.0-20231129151722-fdeea329fbba
golang.org/x/crypto v0.58.0
golang.org/x/crypto/x509roots/fallback v0.0.0-20261020153306-9f2b28d4331a
golang.org/x/exp v0.0.0-20240506185415-9bf2ced13842
golang.org/x/net v0.62.0
golang.org/x/sync v0.24.0
golang.org/x/sys v0.49.0
golang.org/x/text v0.43.0
golang.zx2c4.com/wireguard v0.0.0-20250521234502-f333402bd9cb
google.golang.org/genproto/googleapis/rpc v0.0.0-20260817212433-ac3dfec99bb1
google.golang.org/grpc v1.85.0
google.golang.org/protobuf v1.36.12
gopkg.in/yaml.v2 v2.4.0
layeh.com/gopher-luar v1.0.11
lukechampine.com/blake3 v1.4.1
```

</details>
