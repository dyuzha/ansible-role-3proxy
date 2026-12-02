# Molecule-сценарий `proxmox`

Тест роли на настоящей VM в Proxmox VE: клон cloud-init шаблона, адрес через QEMU Guest Agent, SSH, применение роли, проверка идемпотентности, восстановление после side effect, локальные проверки состояния 3proxy и удаление только созданной тестовой VM.

Разделение ответственности:

| Слой | Что делает |
| OpenTofu (`molecule/proxmox/tofu/`) | жизненный цикл VM: clone, start, destroy |
| Molecule | тестовый жизненный цикл роли: create, prepare, converge, idempotence, side_effect, verify, cleanup, destroy |
| Ansible | содержимое VM: установка и настройка 3proxy |

## Отличия от буквы ТЗ (осознанные)

1. **Драйвер `default`, а не `delegated`.** Это один и тот же delegated-драйвер Molecule: VM создаёт OpenTofu, Molecule только подключается к готовому хосту. В molecule 26.11 плагин регистрируется под именем `default`, значение `delegated` в `driver.name` падает с `Failed to find driver delegated` (проверено на 26.11.1). Поэтому `driver.name: default` + `options.managed: true`.
2. **`side_effect` стоит перед вторым `converge`.** В ТЗ в рекомендуемом списке `side_effect` идёт после `idempotence` и перед `verify`, но тогда остановленный сервис никто не восстанавливает и `verify` проверяет сломанное состояние. Правильная цепочка: `converge` → `idempotence` (`changed=0`) → `side_effect` (стоп 3proxy) → `converge` (восстановление) → `verify`.
3. **Нет скриптов `wait_for_ssh.sh` / `get_vm_ip.sh`.** Логика живёт в одном месте — в `create.yml`: IP берётся из output провайдера (`ipv4_addresses` от Guest Agent), SSH проверяется модулем `wait_for` и реальным `ssh` с нужными опциями. Дублировать это shell-скриптами не нужно.
4. **`community.proxmox` не добавлен.** VM создаёт OpenTofu, модули этой коллекции не используются. В `requirements.yml` сценария только `community.general`, который нужен самой роли (`community.general.make`, `community.general.ufw`).

## Prerequisites

- `tofu` (OpenTofu) в `PATH`; проверено на 1.13.9;
- Molecule и ansible-core из `.venv` репозитория (`.venv/bin/molecule`), проверено на molecule 26.11.1, ansible-core 2.22.0;
- коллекция `community.general` (ставится шагом `dependency` из `molecule/proxmox/requirements.yml`);
- Proxmox VE с node `pve`, пулом `Tofu-pull`, datastore `local-lvm`, мостом `vmbr0` и cloud-init шаблоном `9002`;
- API-токен с правами из `ansible/infra/docs/testing-plan.md` (роль `AnsibleTestVM` на `/pool/Tofu-pull`, `VM.Clone`+`VM.Audit` на `/vms/9002`);
- в шаблоне `9002` установлен и запущен `qemu-guest-agent`, `ciuser` и SSH-ключ пользователя из `sshkeys` (проверяется в `prepare.yml`);
- egress с тестовой VM к GitHub: роль скачивает исходники 3proxy; внешний HTTP/SOCKS E2E не является частью этого сценария.

## Переменные окружения

| Переменная | Обязательна | По умолчанию | Назначение |
|---|---|---|---|
| `PROXMOX_VE_ENDPOINT` | да | — | `https://192.168.88.77:8006/` |
| `PROXMOX_VE_API_TOKEN` | да | — | `user@realm!tokenid=secret`; в вывод не попадает |
| `PROXMOX_VE_INSECURE` | нет | — | `true` для самоподписанного сертификата стенда |
| `MOLECULE_PROXMOX_SSH_USER` | нет | `dyuzha` | пользователь SSH; должен совпадать с `ciuser` шаблона |
| `MOLECULE_PROXMOX_SSH_PRIVATE_KEY` | нет | `~/.ssh/id_ed25519` | приватный ключ, соответствующий `sshkeys` шаблона |
| `MOLECULE_PROXMOX_SSH_PORT` | нет | `22` | порт SSH |
| `MOLECULE_PROXMOX_SSH_TIMEOUT` | нет | `300` | таймаут ожидания SSH, секунды |
| `molecule/proxmox/tofu/molecule.auto.tfvars` | нет | `4030` | локальный `vm_id`; создаётся из `molecule.auto.tfvars.example` для переопределения |
| `MOLECULE_PROXMOX_VM_NAME` | нет | `ansible-test-proxy3` | имя VM |
| `MOLECULE_PROXMOX_TOFU_BIN` | нет | `tofu` | путь к бинарю OpenTofu |

Токен и остальные значения удобно держать в локальном файле (он не в Git):

```bash
set -a; . ~/.config/ansible/pve.env; set +a
```

Секреты не пишутся в файлы репозитория, не попадают в `molecule.yml` и не выводятся: проверки токена и ключа выполняются с `no_log: true`, а вывод `tofu` печатается без значений переменных.

## Что создаётся

| Ресурс | Значение |
|---|---|
| VM ID | явно заданный в локальном `molecule.auto.tfvars` |
| Имя VM | `<MOLECULE_PROXMOX_VM_NAME>` |
| Tags | `molecule`, `molecule-proxmox`, `proxy3` |
| Источник | клон шаблона `9002`, node `pve`, pool `Tofu-pull` |
| Диск | `local-lvm` |
| Сеть | `vmbr0`, адрес по DHCP |
| State и план | `molecule/proxmox/tofu/` (в `.gitignore`) |

Существующий state `tofu/tofu-proxmox-test` не используется и не изменяется. `destroy.yml` вызывает `tofu destroy` только в каталоге `molecule/proxmox/tofu` и после удаления проверяет, что в state не осталось ресурсов. Шаблон `9002`, пул `Tofu-pull`, datastore и чужие VM не затрагиваются: в конфигурации описан единственный ресурс, а `create.yml` отказывается применять план, если в нём есть что-то кроме `create` для `proxmox_virtual_environment_vm.proxy3_test`.

## Команды

```bash
cd roles/proxy3
set -a; . ~/.config/ansible/pve.env; set +a

.venv/bin/molecule list                          # оба сценария: docker и proxmox
.venv/bin/molecule syntax --scenario-name proxmox

# Отдельные шаги (create/converge/destroy меняют реальную инфраструктуру)
.venv/bin/molecule create    --scenario-name proxmox
.venv/bin/molecule prepare   --scenario-name proxmox
.venv/bin/molecule converge  --scenario-name proxmox
.venv/bin/molecule idempotence --scenario-name proxmox
.venv/bin/molecule side-effect --scenario-name proxmox
.venv/bin/molecule converge  --scenario-name proxmox
.venv/bin/molecule verify    --scenario-name proxmox
.venv/bin/molecule destroy   --scenario-name proxmox

# Полный цикл
.venv/bin/molecule test --scenario-name proxmox
```

Проверить изолированный план, ничего не создавая:

```bash
cd molecule/proxmox/tofu
tofu init
tofu validate
tofu plan -var=vm_id=4030 -var=vm_name=ansible-test-proxy3-demo
```

Если прогон упал между `create` и `destroy`, VM остаётся в Proxmox. Убрать её:

```bash
.venv/bin/molecule destroy --scenario-name proxmox
```

## Как читать lifecycle

| Шаг | Что делает | Что доказывает |
|---|---|---|
| `dependency` | `ansible-galaxy collection install -r requirements.yml` | коллекции для роли на месте |
| `cleanup` | останавливает 3proxy, если VM доступна (`ignore_unreachable`, `failed_when: false`) | не блокирует destroy у недоступной VM |
| `destroy` | `tofu destroy` в изолированном state, проверка пустого state | прошлый прогон не оставил VM |
| `syntax` | `ansible-playbook --syntax-check` по `converge.yml` | плейбук синтаксически корректен |
| `create` | env → `tofu init/validate/plan` → проверка плана → `apply` → IPv4 от Guest Agent → instance config → SSH | VM создана, адрес получен от агента, SSH работает |
| `prepare` | OS, systemd, `qemu-guest-agent`, `ss`/`pgrep`/`grep` | гость соответствует ожиданиям, ошибки не маскируются |
| `converge` | роль `proxy3` из рабочей копии, `proxy3_use_ufw: false`, `proxy3_apt_update_cache: false` | роль применяется |
| `idempotence` | второй прогон того же `converge.yml` | `changed=0` |
| `side_effect` | останавливает 3proxy и проверяет, что процесс ушёл | сломанное состояние действительно создано |
| `converge` | тот же плейбук | сервис восстанавливается |
| `verify` | unit enabled, процесс от `proxy3`, порты в конфиге и в `ss`, отсутствие пароля в открытом виде | локальное состояние роли корректно |
| `cleanup` | останавливает 3proxy | мягкая остановка перед удалением |
| `destroy` | `tofu destroy`, проверка пустого state | тестовой VM нет; ничего чужого не удалено |

## Проверки в `verify.yml`

- `3proxy.service` существует и `enabled`; состояние допускает `running` **и** `exited`, потому что 3proxy демонизируется (`Type=simple` + `RemainAfterExit=yes`);
- процесс `3proxy` реально запущен от пользователя `proxy3` (`pgrep -u proxy3 -x 3proxy`);
- `/etc/3proxy/3proxy.cfg` содержит `proxy -n -p<http_port> -a` и `socks -n -p<socks_port>`;
- `ss -ltnH` показывает прослушивание `<http_port>` и `<socks_port>`;
- внешний HTTP/SOCKS5 E2E и запросы через прокси не выполняются в MVP;
- пароль клиента не найден в открытом виде в конфигурации (там только hash).

Порты и клиенты не захардкожены в `verify.yml`: они приходят из `provisioner.inventory.group_vars.proxy3_test` в `molecule.yml` — те же значения использует `converge`.

## Troubleshooting

| Симптом | Причина и что делать |
|---|---|
| `QEMU Guest Agent не сообщил пригодный IPv4` | в шаблоне не работает `qemu-guest-agent`; `prepare.yml` проверяет это раньше, но IP нужен уже в `create` |
| `Не задана обязательная переменная окружения PROXMOX_VE_*` | не загружен `~/.config/ansible/pve.env` |
| `VM ID ... уже занят` | выберите другой свободный `vm_id` в `molecule/proxmox/tofu/molecule.auto.tfvars` |
| `План содержит не только создание тестовой VM` | в state появился чужой ресурс; разберитесь, не запуская apply |
| `Не удалось войти по SSH` | `ciuser` шаблона и `MOLECULE_PROXMOX_SSH_USER` различаются, либо ключа нет в `sshkeys` шаблона |
| `3proxy не запустился или порты не слушаются` | проверьте `systemctl status 3proxy` и `journalctl -u 3proxy` на VM |
| `changed != 0` на `idempotence` | реальный дефект идемпотентности роли; не маскируйте его через `changed_when: false` |
