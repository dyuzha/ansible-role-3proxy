# Спецификация тестирования Ansible-роли через Molecule + OpenTofu + Proxmox

## 1. Назначение

Спецификация определяет стандарт интеграционного тестирования роли `proxy3` на временной VM в Proxmox VE. Она фиксирует границы ответственности компонентов, жизненный цикл теста, требования безопасности, структуру сценария, CI-политику и критерии приёмки.

Спецификация предназначена для репозитория роли `proxy3` и должна применяться к сценарию `molecule/proxmox/`. Docker-сценарий `molecule/docker/` сохраняется как быстрый тестовый уровень и не заменяется Proxmox-сценарием.

## 2. Цели и нецели

### 2.1. Цели

- Проверять роль на реальной VM, максимально близкой к целевой ОС и окружению.
- Проверять установку, конфигурацию, идемпотентность, восстановление сервиса и фактическую работу 3proxy.
- Создавать тестовую VM только из изолированного OpenTofu-проекта и state.
- Исключить изменение шаблона, пула, datastore, сети и чужих VM.
- Обеспечить повторяемый локальный запуск и отдельный запуск на self-hosted CI runner.
- Получать адрес VM динамически через QEMU Guest Agent, а не хранить IP в конфигурации Molecule.

### 2.2. Нецели

- Тестирование самого Proxmox provider средствами Molecule.
- Управление постоянной инфраструктурой через тестовый сценарий.
- Проверка всех вариантов ОС, сетей и конфигураций Proxmox в каждом запуске.
- Использование Molecule как замены полноценным тестам OpenTofu.
- Удаление или изменение существующего Docker-сценария.

## 3. Архитектурные решения

### 3.1. Разделение ответственности

| Компонент | Ответственность |
|---|---|
| OpenTofu | Создание, ожидание готовности и удаление только тестовой VM в Proxmox. |
| `create.yml` | Проверка окружения, plan gate, apply, получение IP, настройка Molecule instance config и проверка SSH. |
| Molecule | Оркестрация жизненного цикла теста и запуск Ansible playbook. |
| `prepare.yml` | Проверка готовности операционной системы и необходимых инструментов. |
| `converge.yml` | Применение локальной роли `proxy3`. |
| Molecule idempotence | Проверка, что повторное применение роли завершается с `changed=0`. |
| `side_effect.yml` | Намеренная остановка 3proxy. |
| Второй `converge` | Восстановление сервиса ролью. |
| `verify.yml` | Проверка конфигурации, процесса и портов локального MVP. |
| `cleanup.yml` | Best-effort очистка гостя перед уничтожением VM. |
| `destroy.yml` | Уничтожение ресурсов OpenTofu и очистка Molecule instance config. |

OpenTofu не должен применять Ansible-конфигурацию. Ansible не должен создавать или удалять VM. Molecule не должен напрямую управлять постоянной инфраструктурой Proxmox.

### 3.2. Driver Molecule

Сценарий использует delegated-модель: VM создаётся внешним OpenTofu, а Molecule подключается к готовой машине по SSH. Имя driver должно соответствовать фактически установленной версии Molecule. Для текущего окружения используется:

```yaml
driver:
  name: default
  options:
    managed: true
```

Нельзя механически заменять `default` на `delegated` без проверки регистрации driver локальной версией Molecule.

### 3.3. Выбор способа вызова OpenTofu

Основным способом является явный вызов бинаря `tofu` через `ansible.builtin.command`. Использование `community.general.terraform` допускается только для простых smoke-тестов без требований к проверке состава plan.

Причины выбора явного CLI:

- можно выполнить `plan -out`;
- можно проверить JSON-представление plan до apply;
- можно применить ровно проверенный plan-файл;
- можно явно проверить state после destroy;
- ошибки и границы безопасности видны в сценарии.

## 4. Жизненный цикл теста

Обязательная последовательность:

```text
→ dependency
→ cleanup
→ destroy
→ syntax
→ create
→ prepare
→ converge
→ idempotence
→ side_effect
→ converge
→ verify
→ cleanup
→ destroy
```

### 4.1. `dependency`

Устанавливаются только реально используемые коллекции Ansible. `community.proxmox` не добавляется, если VM создаётся исключительно OpenTofu и модули этой коллекции в playbook не используются.

### 4.2. Предварительные `cleanup` и `destroy`

Перед новым прогоном сценарий пытается удалить остатки предыдущего запуска. Предварительный `destroy` должен быть безопасен при отсутствии state, VM и SSH-доступа.

### 4.3. `create`

`create.yml` выполняется на localhost и обязан:

1. Проверить доступность OpenTofu.
2. Проверить обязательные переменные окружения.
3. Проверить наличие SSH-ключа без раскрытия пути/секретов в лишних местах.
4. Проверить, что имя VM соответствует тестовому префиксу.
5. Инициализировать OpenTofu в `molecule/proxmox/tofu/`.
6. Выполнить `tofu validate`.
7. Выполнить `tofu plan -out=<ignored-plan-file>`.
8. Прочитать plan через `tofu show -json`.
9. Заблокировать apply, если plan содержит что-либо кроме создания ожидаемой тестовой VM.
10. Применить именно сохранённый и проверенный plan.
11. Дождаться ответа QEMU Guest Agent.
12. Получить IPv4 гостя через OpenTofu output или проверенный Proxmox API-запрос.
13. Исключить loopback, link-local, IPv6 и непригодные адреса.
14. Записать SSH-параметры в Molecule instance config с правами `0600`.
15. Дождаться SSH с ограниченным timeout, `BatchMode=yes` и `UserKnownHostsFile=/dev/null`.

При ошибке после частичного apply `destroy` обязан иметь возможность удалить созданную VM из того же изолированного state.

### 4.4. `prepare`

`prepare.yml` проверяет:

- доступность гостя;
- ОС и архитектуру;
- systemd;
- наличие и состояние QEMU Guest Agent;
- наличие `ss`, `pgrep`, `grep` и других инструментов, требуемых verify;
- возможность выполнения задач с `become`.

Подготовка не должна выполнять бесконечный `apt update` или скрывать ошибки роли. Установка недостающих пакетов допускается только с явным timeout и контролем кеша.

### 4.5. `converge`

`converge.yml` применяет роль из текущей рабочей копии репозитория, а не старую версию из Galaxy. Для базового сценария:

- `become: true`;
- `proxy3_use_ufw: false`, если UFW не является предметом этого сценария;
- тестовые значения портов и клиентов задаются в одном месте в inventory/group vars;
- значения, используемые `converge`, должны быть теми же, что используются `verify`.

### 4.6. Idempotence

Повторный `converge` должен завершиться с `changed=0`. Запрещено маскировать изменения через бездумный `changed_when: false`. Каждое изменение должно быть либо исправлено в роли, либо явно обосновано.

### 4.7. Side effect и восстановление

`side_effect.yml` останавливает сервис 3proxy и проверяет, что процесс действительно остановлен. После него обязательно запускается второй `converge`, который должен восстановить сервис. Только после восстановления выполняется `verify`.

### 4.8. Verify

Проверки должны подтверждать поведение системы, а не только наличие файлов. Минимальный набор:

- unit `3proxy.service` существует и включён;
- процесс `3proxy` запущен от пользователя `proxy3`;
- конфигурация содержит ожидаемые HTTP и SOCKS-порты;
- `ss` показывает прослушивание обоих портов;
- пароль не хранится в конфигурации в открытом виде;
- допустимое состояние systemd учитывает daemonize-поведение 3proxy.

### 4.9. `cleanup`

Очистка гостя выполняется best effort. Недоступность VM не должна блокировать последующий `destroy`. Используются `ignore_unreachable: true` и `failed_when: false` там, где это необходимо.

### 4.10. `destroy`

`destroy.yml` выполняется на localhost и использует только OpenTofu-каталог сценария. Он обязан:

- работать при отсутствии state;
- работать после частичного create;
- не зависеть от SSH;
- запускать `tofu destroy -auto-approve` только в изолированном каталоге;
- проверить, что в state не осталось ресурсов;
- удалить plan-файлы;
- очистить Molecule instance config.

## 5. OpenTofu-проект

### 5.1. Расположение и state

Конфигурация находится в:

```text
molecule/proxmox/tofu/
```

State, lock-файлы, `.terraform/` и plan-файлы сценария не коммитятся. State не должен быть общим с постоянным проектом Proxmox или другим Molecule-сценарием.

### 5.2. Ресурс VM

Конфигурация должна описывать ровно одну тестовую VM:

- clone из cloud-init template `9002`;
- node `pve`;
- pool `Tofu-pull`;
- datastore `local-lvm`;
- network bridge `vmbr0`;
- включённый QEMU Guest Agent;
- `stop_on_destroy = true`;
- явно заданный VM ID и имя тестовой VM;
- tags, позволяющие распознать тестовую VM и orphaned-ресурсы.

Версия provider должна быть закреплена совместимым constraint. Release candidate без необходимости не используется.

### 5.3. Plan safety gate

До apply проверяется JSON plan. Допустим только ресурс ожидаемого адреса и действие `create` для нового запуска. Любые `delete`, `update`, `replace` или ресурсы с другим адресом блокируют apply.

## 6. Параллельные запуски и orphaned VM

Сценарий не управляет параллельными запусками: VM ID задаётся явно, и ответственность за его выбор и координацию лежит на пользователе или CI. Для параллельных job в CI нужен отдельный VM ID на job или блокировка на уровне CI.

После сбоя create допускается поиск orphaned VM по имени и tags тестового сценария. Автоматическое удаление orphaned VM без однозначного подтверждения принадлежности запрещено.

## 7. Секреты и права Proxmox

Секреты не записываются в Git, plan, debug output и командную строку. API token, SSH private key и пароли передаются через environment или секретное хранилище CI. Задачи, которые читают секреты или выполняют запросы с токеном, используют `no_log: true`.

API token должен иметь минимальные права:

- доступ к нужному pool;
- clone и audit исходного template;
- права, необходимые для создания, чтения и удаления только тестовых VM;
- отсутствие полного контроля над `/vms`, если он не требуется.

State содержит инфраструктурные данные и рассматривается как чувствительный артефакт. Для локального запуска допускается изолированный незашифрованный state с правами пользователя. Для CI рекомендуется шифрование state или изоляция и уничтожение рабочего каталога после job.

## 8. Переменные окружения

Обязательные и поддерживаемые переменные документируются в `molecule/proxmox/README.md` и не дублируются с другими именами:

- `PROXMOX_VE_ENDPOINT`;
- `PROXMOX_VE_API_TOKEN`;
- `PROXMOX_VE_INSECURE` — при необходимости для сертификата стенда;
- `MOLECULE_PROXMOX_SSH_USER`;
- `MOLECULE_PROXMOX_SSH_PRIVATE_KEY`;
- `MOLECULE_PROXMOX_SSH_PORT`;
- `MOLECULE_PROXMOX_SSH_TIMEOUT`;
- `MOLECULE_PROXMOX_VM_ID`;
- `MOLECULE_PROXMOX_VM_NAME`;
- `MOLECULE_PROXMOX_TOFU_BIN`.

Значения по умолчанию допустимы только для безопасных локальных параметров. Endpoint, token и credentials не должны иметь фиктивных production-подобных default values.

## 9. CI-политика

### 9.1. Каждый pull request

Без создания VM запускаются:

- `molecule list`;
- `molecule syntax --scenario-name docker`;
- `molecule syntax --scenario-name proxmox`;
- `tofu fmt -check`;
- `tofu init -backend=false`;
- `tofu validate`.

### 9.2. Интеграционный workflow

Полный Proxmox-тест запускается на self-hosted runner с доступом к стенду:

- вручную через `workflow_dispatch`;
- по расписанию;
- перед релизом;
- при изменениях роли или `molecule/proxmox/`.

Runner должен использовать явный VM ID на job или блокировку параллельных запусков. Cleanup/destroy выполняется в финальном CI-шаге `always`, если workflow это поддерживает. Секреты передаются только через CI secret store.

### 9.3. Уровни тестирования

| Уровень | Частота | Назначение |
|---|---|---|
| Docker Molecule | Каждый PR | Быстрый функциональный тест роли, idempotence и side effect. |
| OpenTofu validate | Каждый PR | Проверка синтаксиса и схемы инфраструктурного теста без Proxmox. |
| Proxmox Molecule | Ручной, schedule, release | Интеграционная проверка на реальной VM. |

## 10. Обязательная структура файлов

```text
molecule/proxmox/
├── molecule.yml
├── create.yml
├── prepare.yml
├── converge.yml
├── side_effect.yml
├── verify.yml
├── cleanup.yml
├── destroy.yml
├── requirements.yml
├── README.md
└── tofu/
    ├── provider.tf
    ├── versions.tf
    ├── variables.tf
    ├── vm.tf
    ├── outputs.tf
    └── .gitignore
```

Shell-скрипты для ожидания SSH или получения IP добавляются только при доказанной необходимости. Дублирование логики между shell и Ansible запрещено.

## 11. Критерии приёмки

- Docker-сценарий не изменён так, чтобы потерять существующие проверки.
- Proxmox-сценарий использует delegated-модель и фактическое имя driver текущей Molecule.
- OpenTofu-конфигурация и state изолированы от постоянной инфраструктуры.
- Plan проверяется до apply, а apply использует проверенный plan-файл.
- В plan допускается только ожидаемая тестовая VM.
- VM создаётся из template `9002` на `pve` в pool `Tofu-pull`.
- Используются `local-lvm`, `vmbr0` и QEMU Guest Agent.
- IP не прописан вручную в `molecule.yml`.
- SSH проверяется с timeout и безопасными тестовыми host key options.
- Повторный converge завершается с `changed=0`.
- Side effect останавливает 3proxy, второй converge восстанавливает его.
- Verify проверяет сервис, пользователя процесса, конфигурацию, порты и отсутствие открытого пароля.
- Cleanup не блокирует destroy при недоступной VM.
- Destroy удаляет только ресурсы из изолированного state и подтверждает пустой state.
- Секреты отсутствуют в Git и обычном выводе команд.
- PR CI выполняет syntax и `tofu validate` без создания инфраструктуры.
- Полный Proxmox CI имеет явный VM ID на job и гарантированный cleanup.
- Для Proxmox-запуска ответственность за конфликт VM ID и orphaned VM лежит на пользователе или CI.
- Все команды, которые меняют реальную инфраструктуру, документированы и явно отделены от безопасных проверок.

## 12. Команды проверки

Безопасные команды:

```bash
.venv/bin/molecule list
.venv/bin/molecule syntax --scenario-name docker
.venv/bin/molecule syntax --scenario-name proxmox
cd molecule/proxmox/tofu && tofu fmt -check && tofu init -backend=false && tofu validate
```

Команды, изменяющие инфраструктуру, выполняются только после проверки переменных, state path, VM ID и plan:

```bash
.venv/bin/molecule test --scenario-name proxmox
```

Для ручной диагностики допускаются отдельные шаги:

```bash
.venv/bin/molecule create --scenario-name proxmox
.venv/bin/molecule prepare --scenario-name proxmox
.venv/bin/molecule converge --scenario-name proxmox
.venv/bin/molecule idempotence --scenario-name proxmox
.venv/bin/molecule verify --scenario-name proxmox
.venv/bin/molecule destroy --scenario-name proxmox
```

`create`, `converge`, `verify` и `destroy` в Proxmox-сценарии считаются операциями над реальной инфраструктурой. Перед их запуском необходимо проверить, что используется именно `molecule/proxmox/tofu/`, а VM ID и имя принадлежат тестовому сценарию.

## 13. Источники решений

Спецификация основана на анализе:

- `haxwithaxe/molecule-delegated-tofu-example` — минимальный delegated + OpenTofu lifecycle;
- `haxwithaxe/tofu-proxmox-molecule-delegate` — базовый Proxmox VM pattern;
- `luminare-dev/infra-edge-lab` — CI, идемпотентность, cleanup, поведенческие проверки и orphaned-resource practices;
- `idealista/clickhouse_role` — практика функциональных проверок роли, с учётом устаревшего стека;
- `cisagov/molecule-iam-user-tf-module` — отделение Terraform-компонента и его CI;
- текущий сценарий `proxy3` — plan safety gate, изолированный state, Guest Agent и безопасный destroy.

Подробное исследование с URL и привязкой к файлам хранится в `docs/research-molecule-tofu.md`.
