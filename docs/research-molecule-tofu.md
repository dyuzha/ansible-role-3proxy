# Исследование: Molecule + Terraform/OpenTofu на примере пяти GitHub-репозиториев

Дата подготовки: по состоянию содержимого репозиториев на момент чтения (метаданные API GitHub:
`pushed_at` у каждого репозитория указан в разделе 2). Все утверждения ниже получены чтением
первичных источников: файлов репозиториев (`raw.githubusercontent.com` / API GitHub), исходников
Molecule (`ansible/molecule`, ветка `main`), документации Molecule и документации модуля
`community.general.terraform`.

---

## 1. Резюме (TL;DR)

1. Из пяти репозиториев только **один** (`haxwithaxe/molecule-delegated-tofu-example`) реализует
   ровно то, что нужно роли `proxy3`: Molecule-сценарий, в котором жизненным циклом тестовой машины
   управляет OpenTofu через `community.general.terraform`, а Molecule отвечает только за тестовый
   цикл и подключается к готовому хосту по SSH. Это delegated-паттерн («Molecule делегирует
   создание/удаление инстанса внешнему инструменту»).
2. `luminare-dev/infra-edge-lab` — самый зрелый пример **разделения слоёв** (OpenTofu владеет
   инфраструктурой, Ansible — содержимым, Molecule — только роли), но Molecule там **не использует
   Terraform/OpenTofu вообще** (docker-драйвер, systemd-контейнеры). Ценность репозитория — в
   инженерных практиках: двухуровневая проверка идемпотентности, гарантированный destroy через
   `trap`, обнаружение «осиротевших» ресурсов по labels, матрица CI и стабильное имя проверки.
3. `idealista/clickhouse_role` и `cisagov/molecule-iam-user-tf-module` — исторические/смежные
   примеры: первый показывает устаревший (Molecule 3.x, Travis) стиль docker-сценария, второй —
   обратное направление: Terraform-модуль, который создаёт IAM-пользователя **для** Molecule-тестов.
   Как образец архитектуры Molecule + Terraform они не пригодны, но дают материал по CI- и
   security-практикам.
4. Текущая реализация `molecule/proxmox` в роли `proxy3` **архитектурно сильнее** всех пяти
   репозиториев в части контроля над инфраструктурой (план → проверка состава плана → apply
   проверенного плана → проверка пустого state после destroy). Слабое место — отсутствие CI для
   этого сценария и локальный незашифрованный state.

---

## 2. Пять репозиториев: что это и как устроено

### 2.1 `haxwithaxe/molecule-delegated-tofu-example`

- URL: <https://github.com/haxwithaxe/molecule-delegated-tofu-example>
- Метаданные (API): создан 2025-11-02, `pushed_at` 2025-11-17, default branch `main`, лицензия
  GPL-3.0, 0 звёзд, каталога `.github/` нет → **CI отсутствует**.
- Файлы (все в корне, подтверждено листингом API): `LICENSE`, `README.md`, `converge.yml`,
  `create.yml`, `destroy.yml`, `molecule.yml`, `vars.yml`, `verify.yml`.

**Идея.** Пример сценария `hello-delegated`: Molecule ничего не создаёт сам, а вызывает
`community.general.terraform` с `binary_path: /usr/bin/tofu` на заранее склонированный
OpenTofu-проект из второго репозитория.

**`molecule.yml`** (<https://github.com/haxwithaxe/molecule-delegated-tofu-example/blob/main/molecule.yml>):

- ключа `driver:` **нет вообще** (с Molecule 6 драйвер можно не указывать — по умолчанию
  используется delegated/default);
- `platforms: [{name: debian-13, image: debian-13-latest}]` — платформа описана как «то, что создаст
  tofu», имя совпадает с переменной, передаваемой в tofu;
- `dependency.name: galaxy` с `requirements-file: requirements.yml`;
- `ansible.playbooks` переназначает все шаги (`create/ converge/ destroy/ cleanup/ prepare/
  side_effect/ verify`) на файлы в корне;
- `scenario.test_sequence` задан явно: `dependency, cleanup, destroy, syntax, create, prepare,
  converge, idempotence, side_effect, verify, cleanup, destroy`;
- в `ansible.executor.args.ansible_playbook` осталась заглушка `--inventory=/path/to/inventory.yml`.

**`create.yml`** (<https://github.com/haxwithaxe/molecule-delegated-tofu-example/blob/main/create.yml>):

1. `ansible.builtin.git` клонирует `tofu_project_repo` (ref `tofu_project_version`) в
   `{{ lookup('env','MOLECULE_EPHEMERAL_DIRECTORY') }}/tofu_project`, `no_log: yes`;
2. `community.general.terraform` с `state: present` (по умолчанию), `force_init: "{{ tofu_project_deploy.changed }}"`,
   переменные `distro`, `molecule_instance`, `molecule_scenario`, `proxmox_*`; `loop: molecule_yml.platforms`;
3. блок «Create instance config» выполняется **только при `server.changed`**: собирает
   `instance_conf` из `item.outputs.instance.value` и `item.outputs.ipv4_address.value`, пишет
   `molecule_instance_config` (`mode: 0600`);
4. далее безусловный `slurp` уже записанного файла (страховка для повторного прогона, когда
   tofu не внёс изменений), `add_host` и `wait_for` по SSH-порту с `search_regex: OpenSSH`.

**`destroy.yml`** (<https://github.com/haxwithaxe/molecule-delegated-tofu-example/blob/main/destroy.yml>):
тот же `git`, затем `community.general.terraform: state: absent` по всем платформам, затем
«обязательная для Molecule» очистка instance config — но запись `{}` защищена
`when: server.changed`, т.е. при пустом destroy файл остаётся прежним.

**`converge.yml` / `verify.yml`** (<https://github.com/haxwithaxe/molecule-delegated-tofu-example/blob/main/converge.yml>,
<https://github.com/haxwithaxe/molecule-delegated-tofu-example/blob/main/verify.yml>): создают и
проверяют флаговый файл `/tmp/hello-tofu-delegate`. Это **иллюстрация механики, а не тест роли**.

**Уроки:**

- минимальный рабочий каркас delegated+tofu — 4 плейбука и один `vars.yml`;
- `community.general.terraform` сам идемпотентен (наличие state определяет, нужен ли init/apply),
  поэтому «второй converge» не пересоздаёт ВМ;
- ⚠️ `when: server.changed` — хрупкое место: при потере state или ручном удалении ВМ Molecule
  продолжит работать со старым `instance_config.yml`;
- ⚠️ секреты (`proxmox_password`) передаются как переменные tofu → видны в логах/аргументах;
  здесь частично прикрыто `no_log: yes` на задачах;
- ⚠️ README предписывает раскладывать файлы в `molecule/hello-delegated/`, а в репозитории они
  лежат в корне → «как есть» не запускается, это шаблон для копирования.

### 2.2 `haxwithaxe/tofu-proxmox-molecule-delegate`

- URL: <https://github.com/haxwithaxe/tofu-proxmox-molecule-delegate>
- Метаданные (API): создан 2025-11-02, `pushed_at` 2025-11-17, **default branch `example`**,
  лицензия GPL-3.0, язык HCL, CI отсутствует.
- Файлы: `.gitignore`, `LICENSE`, `README.md`, `main.tf`, `variables.tf`.

**`main.tf`** (<https://github.com/haxwithaxe/tofu-proxmox-molecule-delegate/blob/example/main.tf>):

- провайдер `telmate/proxmox` версии `3.0.2-rc05` (release candidate — риск для воспроизводимости);
- `provider "proxmox"` содержит **жёстко прописанный** `pm_api_url = "https://ank.haxwith.casa:8006/api2/json"`,
  логин/пароль — из переменных;
- один ресурс `proxmox_vm_qemu.molecule_test`, имя `"molecule-${var.distro}-${var.molecule_scenario}"`,
  `clone = var.proxmox_template_id`, `full_clone = false`, `agent = 1`, `agent_timeout = 300`;
- outputs: `vmid`, `instance` (= `var.molecule_instance`), `ipv4_address` и `ipv6_address`
  (`sensitive = true`).

**`variables.tf`** (<https://github.com/haxwithaxe/tofu-proxmox-molecule-delegate/blob/example/variables.tf>):
обязательные `distro`, `molecule_instance`, `molecule_scenario`, `proxmox_password` (`sensitive`),
`proxmox_user`, `proxmox_template_id`; опциональные `bridge_nic=vmbr0`, `cpu_cores=2`,
`disk_size=8G`, `memory_size=512`, `proxmox_target_node=ank`, `proxmox_storage_pool=base-images`.

**Наблюдения и дефекты (инференс из кода):**

- переменная `molecule_instance` используется **только в output**, но не в имени ВМ → при нескольких
  платформах `create.yml` в цикле применит один и тот же ресурс несколько раз, и все итерации будут
  ссылаться на одну ВМ. Для мультиплатформенного сценария (Debian + Ubuntu) это блокер;
- `ipv4_address` помечен `sensitive`, но Molecule читает `item.outputs.ipv4_address.value` — значение
  попадает в `instance_config.yml` (права 0600) и в незашифрованный state tofu;
- жёсткий URL Proxmox и дефолты под конкретный стенд (`ank`, `base-images`) → репозиторий не
  переиспользуемый, это «мой стенд, как пример»;
- провижининг адреса через `agent = 1` + `agent_timeout` — тот же приём, что в `proxy3`
  (`agent { wait_for_ip { ipv4 = true } }`), но без явной проверки «пригодности» адреса
  (нет отбрасывания `127.*` и `169.254.*`).

### 2.3 `luminare-dev/infra-edge-lab`

- URL: <https://github.com/luminare-dev/infra-edge-lab>
- Метаданные (API): создан 2026-10-21, `pushed_at` 2026-11-27, default branch `main`,
  лицензия Apache-2.0, темы включают `molecule` и `opentofu`, 3 открытых issue, CI активен
  (badge в README).
- Ключевые файлы: `.config/molecule/config.yml`, `ansible/roles/<role>/molecule/default/*`,
  `tofu/` (модули и окружения), `scripts/render_inventory.py`, `scripts/e2e_local.sh`,
  `scripts/check_tofu.sh`, `.github/workflows/{ci.yml,reusable-ci.yml,e2e-local.yml,apply.yml,plan.yml,drift.yml,...}`,
  `Taskfile.yml`.

**Архитектура (README, <https://github.com/luminare-dev/infra-edge-lab/blob/main/README.md>).**
OpenTofu создаёт хосты (systemd-контейнеры локально, ВМ в Proxmox, cloud-серверы), туннель
Cloudflare и DNS; каждое окружение возвращает одинаковый output `hosts`, который
`scripts/render_inventory.py` превращает в Ansible-инвентарь; далее `ansible/playbooks/site.yml`
настраивает хосты коллекциями и ролями. Molecule отвечает **только** за поштучное тестирование ролей.

**Общий конфиг Molecule** (<https://github.com/luminare-dev/infra-edge-lab/blob/main/.config/molecule/config.yml>):

- Molecule читает `.config/molecule/config.yml` из корня и **накладывает** на него
  `molecule/<scenario>/molecule.yml` → сценарий роли содержит только то, что специфично для роли
  (в `ansible/roles/docker/molecule/default/molecule.yml` — одна строка `scenario.name: default`,
  <https://github.com/luminare-dev/infra-edge-lab/blob/main/ansible/roles/docker/molecule/default/molecule.yml>);
- `dependency.enabled: false` — коллекции приходят из пакета `ansible` в `requirements-test.txt`,
  Galaxy в CI не используется (ускоряет и убирает сетевую зависимость);
- `driver.name: docker`, две платформы `lab-${MOLECULE_ROLE:-role}-debian13` и `...-ubuntu2404`,
  образы собираются из `images/systemd-host/Dockerfile` (`buildargs.BASE`), `privileged: true`,
  `cgroupns_mode: host`, монтирование `/sys/fs/cgroup`, `tmpfs` c `exec` для `/var/lib/docker` и
  `/var/lib/containerd`;
- имена инстансов содержат имя роли → на одном docker-демоне не конфликтуют разные роли/проекты;
- `ansible.env.ANSIBLE_ROLES_PATH` указывает на `ansible/roles`, чтобы `converge.yml` мог делать
  `include_role: name: <role>`;
- `test_sequence`: `dependency, destroy, syntax, create, prepare, converge, idempotence, verify,
  destroy` — **лишний `destroy` перед `syntax`** для уборки после прерванного прогона, `cleanup`
  не используется вовсе.

**Фикстуры вместо реальной инфраструктуры.** `prepare.yml` роли docker
(<https://github.com/luminare-dev/infra-edge-lab/blob/main/ansible/roles/docker/molecule/default/prepare.yml>)
создаёт layout nftables, который пишет базовая роль, и пользователя для `docker_users` — то есть
тест не зависит от другой роли и остаётся быстрым.

**Сильный `verify.yml`** (<https://github.com/luminare-dev/infra-edge-lab/blob/main/ansible/roles/docker/molecule/default/verify.yml>).
Проверяется не «сервис запущен», а поведение: содержимое `/etc/docker/daemon.json` сравнивается
целиком с ожидаемым словарём; checksum GPG-ключа и строка `Signed-By` в sources; свойства unit
(`PartOf`, `After`, `StartLimitBurst`); правила forward-chain; реальный контейнер с публикацией порта
и проверка, что порт слушает **толь��о** `127.0.0.1`; негативный кейс «убрали drop-in → контейнер
потерял egress»; серия из шести рестартов nftables в минуту с проверкой, что Docker выжил; и
**негативные проверки самой роли** через `block/rescue` (`include_role` с
`docker_forbidden_groups: "{{ group_names }}"` и с публичным `docker_default_bind_ip` должны
упасть с конкретным сообщением).

**CI** (<https://github.com/luminare-dev/infra-edge-lab/blob/main/.github/workflows/ci.yml>):

- `permissions: {}` на уровне workflow, все actions закреплены по SHA, Python-зависимости
  ставятся `--require-hashes`, внешние бинарники (actionlint, go-task, tofu/tflint/trivy)
  скачиваются с проверкой sha256;
- job `ci` → `reusable-ci.yml` (yamllint, markdownlint, actionlint, zizmor, forbid-words, unit-тесты,
  `ansible-lint` через `scripts/run_tests.sh`);
- job `secrets` → `reusable-gitleaks.yml`;
- job `tofu` → `scripts/check_tofu.sh` по шагам `fmt, validate, tflint, iac (trivy config), test
  (tofu test с mock-провайдерами), integration (docker_host на docker-демоне раннера),
  compat (terraform validate)`;
- job `plan` (molecule-plan) **обнаруживает** роли с Molecule-сценарием (`find ansible/roles -path
  '*/molecule/default/molecule.yml'`), matrix `role × [debian13, ubuntu2404]`, каждый job запускает
  `molecule test --platform-name ...`; финальный job `molecule` — единое стабильное имя проверки,
  который падает, если план или любой сценарий упал/был пропущен при непустом списке ролей.

**E2E окружения** (<https://github.com/luminare-dev/infra-edge-lab/blob/main/.github/workflows/e2e-local.yml>,
<https://github.com/luminare-dev/infra-edge-lab/blob/main/scripts/e2e_local.sh>): запускается на
каждом PR без секретов и без аккаунта: `tofu init/apply` → инвентарь → коллекции → первая
конфигурация → **вторая конфигурация, где каждая строка PLAY RECAP обязана быть `changed=0`** →
**`tofu plan -detailed-exitcode`, который обязан вернуть 0** → smoke-тесты → тест восстановления
из бэкапа → `destroy` в `trap EXIT` → проверка, что на docker-демоне не осталось контейнеров с
labels `managed-by=tofu, env=local`. State шифруется случайным паролем прогона
(`TF_VAR_state_passphrase`), а скрипт **отказывается стартовать**, если найден state от прошлого
прогона.

**Ограничения (README, раздел Limitations):** окружения `lab`, `demo`, `showcase` только
валидированы и протестированы с mock-провайдерами, «вживую» не применялись; Molecule работает
только на Docker и не тестирует Proxmox/cloud-пути.

**Уроки для `proxy3`:** двухуровневая идемпотентность (Ansible `changed=0` **и** `tofu plan` без
изменений), гарантированный destroy через `trap`, проверка «ничего не осталось» по labels,
запрет старта поверх чужого state, единое стабильное имя CI-проверки для branch protection.

### 2.4 `idealista/clickhouse_role`

- URL: <https://github.com/idealista/clickhouse_role>
- Метаданные (API): создан 2020-11-03, `pushed_at` **2024-12-19**, default branch `main`,
  Apache-2.0, 17 звёзд.
- Файлы Molecule: `molecule/default/{molecule.yml, Dockerfile.j2, converge.yml, verify.yml,
  group_vars/clickhouse_group.yml, tests/test_app.yml, config_files/**, files/jdbc-drivers/…}`;
  CI: `.travis.yml`; зависимости: `Pipfile`, `test-requirements.txt`.

**Сценарий** (<https://github.com/idealista/clickhouse_role/blob/main/molecule/default/molecule.yml>):

- `driver.name: docker`, `platforms[0].image: ${MOLECULE_DISTRO:-debian:bullseye-slim}`,
  `privileged: false` + `capabilities: [SYS_ADMIN]`, `cgroupns_mode: host`,
  `command: /lib/systemd/systemd`, `stop_signal: RTMIN+3`;
- образ собирается из `Dockerfile.j2` (<https://github.com/idealista/clickhouse_role/blob/main/molecule/default/Dockerfile.j2>),
  который ставит `systemd`, `sudo`, `python3`, `iproute2`, `ca-certificates` — это «managed» режим
  docker-драйвера (Molecule строит образ сам);
- `exposed_ports: 8123/9000/9019` и `published_ports: ["0.0.0.0:8123:8123/tcp", …]` — порты
  публикуются на все интерфейсы хоста-раннера;
- `lint:` внутри `molecule.yml`, `provisioner.log: True`, `provisioner.options.vvv: True` — ключи
  эпохи Molecule 3.x, в Molecule 6+/26 они не поддерживаются;
- `verifier.name: ansible`, но фактически `verify.yml`
  (<https://github.com/idealista/clickhouse_role/blob/main/molecule/default/verify.yml>) скачивает
  **Goss v0.3.13** с GitHub (checksum sha256 закреплён), копирует `tests/test_*.yml` и запускает
  `goss validate`, затем `fail` при `rc != 0`. То есть «ansible verifier» используется как
  транспорт для Goss;
- `converge.yml` — тривиальный: `hosts: clickhouse_group`, `roles: [clickhouse_role]`.

**CI** (<https://github.com/idealista/clickhouse_role/blob/main/.travis.yml>): Travis, `dist: focal`,
Python 3.11, `services: docker`, `pipenv sync`, `MOLECULE_DISTRO=debian:bullseye-slim`,
`pipenv run molecule test`. Бейдж в README ведёт на `travis-ci.org`, который **выключен с июня
2021** (<https://www.travis-ci.com/blog/2021-05-07-orgshutdown/>) → статус сборки в README
недостоверен, фактический CI-сигнал отсутствует.

**Уроки:** понятная, но устаревшая модель (managed docker + Goss); для `proxy3` полезен только
приём «проверки поведения сервиса отдельным инструментом», а не архитектура. Публикация портов на
`0.0.0.0` в тесте — то, чего в `proxy3` делать не нужно.

### 2.5 `cisagov/molecule-iam-user-tf-module`

- URL: <https://github.com/cisagov/molecule-iam-user-tf-module>
- Метаданные (API): создан 2020-03-20, `pushed_at` 2026-07-06, лицензия CC0-1.0, 2 звезды.
- Файлы: `README.md`, `user.tf`, `locals.tf`, `outputs.tf`, `variables.tf`, `versions.tf`,
  `providers.tf`, `assume_parameterstorereadonly_role.tf`, `parameterstorereadonly_role.tf`,
  `examples/basic_usage/{main.tf,outputs.tf,versions.tf,.terraform.lock.hcl,README.md}`,
  `.github/workflows/{build.yml,codeql-analysis.yml,dependency-review.yml,label-prs.yml,sync-labels.yml}`,
  `.pre-commit-config.yaml`, `setup-env`, `bump-version`.

**Что это.** Не сценарий Molecule, а **Terraform-модуль**, создающий IAM-пользователя и роль,
которые затем используются CI Molecule для тестирования Ansible-роли в AWS (README:
«A Terraform module for creating an IAM user suitable for use in Molecule testing of an Ansible
role», <https://github.com/cisagov/molecule-iam-user-tf-module/blob/develop/README.md> — ветка
`develop` указана по ссылкам внутри README).

**Архитектура модуля:**

- `versions.tf` (<https://github.com/cisagov/molecule-iam-user-tf-module/blob/develop/versions.tf>):
  `required_version = ">= 1.1"`, `hashicorp/aws >= 4.9`;
- `locals.tf` (<https://github.com/cisagov/molecule-iam-user-tf-module/blob/develop/locals.tf>):
  `role_name = "Test-<entity>"`, `user_name = "test-<entity>"`, `ssm_needed = length(ssm_parameters) > 0 ? 1 : 0`;
- `user.tf` (<https://github.com/cisagov/molecule-iam-user-tf-module/blob/develop/user.tf>):
  композиция двух внешних модулей (`cisagov/ci-iam-user-tf-module`,
  `cisagov/ssm-read-role-tf-module`), `aws_iam_role_policy_attachment` c `count = local.ssm_needed`
  и блок `moved` для миграции адреса ресурса (аккуратная эволюция модуля);
- провайдеры передаются алиасами (`aws`, `aws.images-provisionaccount`, `aws.images-ssm`) —
  пример в `examples/basic_usage/main.tf`
  (<https://github.com/cisagov/molecule-iam-user-tf-module/blob/develop/examples/basic_usage/main.tf>)
  использует три AWS-профиля (`cool-users-provisionaccount`, `cool-images-provisionaccount`,
  `cool-images-provisionparameterstorereadroles`) и `default_tags`;
- `outputs.tf`: `access_key` (`sensitive = true`), `role`, `user`.

**CI** (<https://github.com/cisagov/molecule-iam-user-tf-module/blob/develop/.github/workflows/build.yml>):
job `diagnostics` (preamble-action) → job `lint`: `pre-commit run --all-files`, где подключены
`terraform_fmt`, `terraform_validate`, `terraform_providers_lock` (4 платформы:
darwin_amd64/arm64, linux_amd64/arm64), `ansible-lint`, `pip-audit`, `gosec`, `staticcheck`,
`check-github-workflows` и др. (<https://github.com/cisagov/molecule-iam-user-tf-module/blob/develop/.pre-commit-config.yaml>).
**`terraform plan/apply` в CI нет** — только статическая проверка, потому что нужны реальные
AWS-креды. Дополнительно: CodeQL, dependency-review, sync-labels.

**Уроки:** (а) права/идентичность для тестов можно выносить в отдельный Terraform-модуль с
versioned `source` и OIDC-подобной моделью; (б) `terraform_providers_lock` на 4 платформы — дешёвый
способ не ломать lock-файл на разных раннерах; (в) сама модель (долгоживущий `access_key` в
output) устарела — для новых проектов лучше OIDC; для `proxy3` неприменимо, т.к. там Proxmox-токен,
а не AWS IAM.

---

## 3. Molecule: как устроен delegated-драйвер и жизненный цикл (первичные источники)

### 3.1 Документация

- <https://docs.ansible.com/projects/molecule/configuration/> — раздел «Driver → Delegated»:
  delegated — драйвер по умолчанию; `Managed` — поведение по умолчанию для всех драйверов; автор
  сценария обязан реализовать `create.yml` и `destroy.yml` и **соблюдать instance-config API**:
  список словарей с `address`, `instance`, `user`, `port` (строка), `identity_file` (взаимоисключимо
  с `password`), `shell_type`, `password`, `become_method`, `become_pass`; **destroy обязан сбросить
  instance-config**. Там же: `driver.options.managed: false` — Molecule вообще пропускает
  create/destroy, `login_cmd_template`, `safe_files`, `ansible_connection_options`.
- Переменные окружения (там же): `MOLECULE_INSTANCE_CONFIG`, `MOLECULE_EPHEMERAL_DIRECTORY`
  (обычно `~/.cache/molecule/<role>/<scenario>`), `MOLECULE_SCENARIO_DIRECTORY`,
  `MOLECULE_PROJECT_DIRECTORY`, `MOLECULE_SCENARIO_NAME` и др. — именно их используют плейбуки
  `create.yml` в обоих haxwithaxe-репозиториях и в `proxy3`.
- <https://docs.ansible.com/projects/molecule/workflow/> — последовательность `molecule test`:
  `dependency → cleanup → destroy → syntax → create → prepare → converge → idempotence → side_effect
  → verify → cleanup → destroy`; таблица «action → playbook»; `cleanup` описан как «очистить внешние
  ресурсы перед destroy»; `idempotence` — повторный запуск converge, успех при `changed=0`;
  `molecule test --destroy=never` для отладки.
- <https://docs.ansible.com/projects/molecule/ansible-native/> — ansible-native конфигурация: без
  `platforms`, инвентарь берётся из `ansible.executor.args.ansible_playbook`; Molecule генерирует
  только supplemental inventory. Для delegated-сценариев это альтернатива instance-config.

### 3.2 Исходники (ветка `main`)

- `src/molecule/driver/delegated.py`
  (<https://github.com/ansible/molecule/blob/main/src/molecule/driver/delegated.py>): класс
  `Delegated`, `title = "Default driver, user is expected to manage provisioning of test resources."`,
  в конструкторе `self._name = "default"`. `login_cmd_template` собирается как
  `ssh {address} -l {user} -p {port} -i {identity_file} …`; `ansible_connection_options()` маппит
  instance-config в `ansible_host/ansible_user/ansible_port/ansible_private_key_file/ansible_password`
  (+ `become_*`, `winrm_*`, `shell_type`, `connection`); при отсутствии записи в instance-config —
  fallback на реальный инвентарь (`ansible-inventory --host`).
- `src/molecule/driver/base.py`
  (<https://github.com/ansible/molecule/blob/main/src/molecule/driver/base.py>):
  `delegated` — это свойство `self.name == "default"`; `instance_config` = `<ephemeral>/instance_config.yml`;
  `managed` = `options["managed"]`; `status()` предполагает, что инстанс создан, если прошёл action
  `create`.
- `src/molecule/model/schema_v3.py` и `src/molecule/data/molecule.json`
  (<https://github.com/ansible/molecule/blob/main/src/molecule/data/molecule.json>): enum
  `driver.name` содержит и `"delegated"`, и `"default"`. То есть **схема принимает `delegated`**, но
  плагин зарегистрирован под именем `default` → конфиг проходит валидацию, а затем падает при
  разрешении драйвера (`Failed to find driver delegated`, см.
  <https://github.com/ansible/molecule/discussions/4048>). Это ровно то, что уже зафиксировано в
  `molecule/proxmox/README.md` роли `proxy3` («проверено на 26.11.1»).
- Переименование: PR <https://github.com/ansible/molecule/pull/3960> «Rename delegated driver to
  default» (Fixes #3931, milestone «Molecule 6», смержен 2023-07-10); в заметках предрелиза
  v6.0.0b0 пункт «Rename delegated driver to default (#3960)» присутствует
  (<https://newreleases.io/project/github/ansible/molecule/release/v6.0.0b0>), в финальных заметках
  v6.0.0 (<https://github.com/ansible/molecule/releases/tag/v6.0.0>) — пункт «Avoid skipping create
  and destroy steps on delegated (#3949)».

**Практический вывод:** в `molecule.yml` писать `driver.name: default` (+ `options.managed: true`
для delegated-поведения); `delegated` оставлен в схеме как устаревшее имя и не загружается без
внешнего плагина.

### 3.3 Terraform/OpenTofu внутри Molecule: три паттерна

| Паттерн | Кто создаёт | Как | Примеры из выборки |
|---|---|---|---|
| A. Shell-out | `create.yml`/`destroy.yml` вызывают `tofu init/plan/apply/destroy` через `ansible.builtin.command` | полный контроль, можно проверять план до apply | `proxy3` (`molecule/proxmox/create.yml`, `destroy.yml`) |
| B. Модуль `community.general.terraform` | тот же delegated-драйвер, но провижининг делает модуль | меньше кода, идемпотентность по state, outputs в `server.results[].outputs` | `haxwithaxe/molecule-delegated-tofu-example` |
| C. Вне Molecule | OpenTofu создаёт окружение, Molecule тестирует только роли | два независимых контура: e2e окружения + per-role Molecule | `luminare-dev/infra-edge-lab` |

**`community.general.terraform` — существенные параметры**
(док: <https://docs.ansible.com/ansible/latest/collections/community/general/terraform_module.html>,
исходник: <https://github.com/ansible-collections/community.general/blob/main/plugins/modules/terraform.py>):

- `state`: `planned | present (default) | absent`;
- `binary_path` — путь к бинарю, используется «как есть» → `/usr/bin/tofu` работает;
- `project_path` (обязателен), `state_file`, `plan_file`, `workspace`, `purge_workspace`;
- `force_init` (init только если state-файла нет/он нечитаем; по умолчанию `false`),
  `overwrite_init` (по умолчанию `true`), `init_reconfigure`, `backend_config` / `backend_config_files`,
  `plugin_paths`, `provider_upgrade`;
- `variables` + `complex_vars` (по умолчанию только строки/числа);
- `lock` / `lock_timeout`, `parallelism`, `check_destroy` (не применять, если план что-то удаляет),
  `targets`;
- возвращает `outputs` в формате `{ name: { sensitive, type, value } }` и `command`;
- **явное предупреждение в документации:** пароли, переданные через `variables`, видны в логе —
  нужен `no_log: true`;
- `get_version()` в исходнике выполняет `[bin_path, "version", "-json"]` и читает поле
  `terraform_version` — OpenTofu это поле сохраняет (см. <https://github.com/opentofu/opentofu/issues/1747>
  и пример JSON в документации OpenTofu <https://opentofu.org/docs/cli/commands/version/>), поэтому
  модуль работает с `tofu`. **Уверенность: средняя** — проверка через `source_check` дала статус
  `unclear` (автоматическая оценка недоступна), вывод сделан по исходнику модуля и по документации
  OpenTofu, но не подтверждён запуском.

---

## 4. Сравнительная таблица

| Критерий | haxwithaxe/delegated-tofu-example | haxwithaxe/tofu-proxmox-delegate | luminare-dev/infra-edge-lab | idealista/clickhouse_role | cisagov/molecule-iam-user-tf-module |
|---|---|---|---|---|---|
| Тип | Molecule-сценарий (delegated) | OpenTofu-проект для него | Моно-репозиторий IaC: tofu + Ansible + Molecule-роли | Ansible-роль + Molecule (docker) | Terraform-модуль (IAM для Molecule) |
| Драйвер Molecule | не указан (default/delegated) | — | `docker` (managed) | `docker` (managed, Dockerfile.j2) | — |
| Кто создаёт инфраструктуру | `community.general.terraform` → tofu | `telmate/proxmox` | OpenTofu (контейнеры/ВМ/cloud) | docker-драйвер | AWS-провайдер |
| Где state | `<ephemeral>/tofu_project/terraform.tfstate` | локальный state проекта | `tofu/envs/<env>/terraform.tfstate`, шифруется паролем прогона | нет (образ контейнера) | remote/lock — на усмотрение вызывающего |
| Идемпотентность | `idempotence` (Ansible) + tofu сам по state | — | `changed=0` **и** `tofu plan -detailed-exitcode` | `idempotence` | — |
| Гарантия cleanup | `cleanup`+`destroy` в test_sequence; destroy пишет `{}` только при `changed` | — | `trap EXIT` + проверка контейнеров по labels + отказ старта поверх старого state | destroy драйвера | — |
| CI | **нет** | **нет** | сильный: матрица роль×платформа, gitleaks, trivy, tofu test, e2e без секретов | Travis (`travis-ci.org`, мёртв с 2021) | только линтеры (pre-commit), без plan/apply |
| Секреты в тестах | `proxmox_password` в vars.yml → переменная tofu | `proxmox_user/password`, жёсткий URL API | SOPS для окружений; в CI секретов нет | нет секретов, но порты наружу 0.0.0.0 | IAM `access_key` в output (`sensitive`) |
| Проверяемость (verify) | флаговый файл (демо) | — | очень сильная, включая негативные кейсы | Goss-тесты | — |
| Актуальность | ноя-2025, Molecule 6+ | ноя-2025, provider `3.0.2-rc05` | ноя-2026, активен | 2024-12, Molecule 3.x, Travis | июл-2026, Terraform >= 1.1 |
| Применимость к `proxy3` | **высокая** (как референс delegated+tofu) | средняя (пример HCL для Proxmox) | **высокая** (практики CI/идемпотентности/cleanup) | низкая (устаревшая модель) | низкая (другая задача) |

---

## 5. Безопасность: что показывают источники

| Аспект | Наблюдение | Источник |
|---|---|---|
| Пароли в переменных tofu | документация модуля прямо предупреждает, что `variables` попадают в лог; нужен `no_log` | <https://docs.ansible.com/ansible/latest/collections/community/general/terraform_module.html> |
| `no_log` на провижининге | `create.yml`/`destroy.yml` haxwithaxe ставят `no_log: yes` на git и terraform-задачи | <https://github.com/haxwithaxe/molecule-delegated-tofu-example/blob/main/create.yml> |
| Sensitive outputs | `ipv4_address`/`ipv6_address` помечены `sensitive`, но Molecule читает `.value` и пишет в `instance_config.yml` (0600) | main.tf (см. 2.2), create.yml (см. 2.1) |
| Секреты в argv | `proxy3`: токен передаётся `curl --config -` (stdin), проверки с `no_log`, значения не печатаются | `molecule/proxmox/create.yml`, `molecule/proxmox/README.md` |
| Токен/ключ только из env | `provider "proxmox" {}` без аргументов, `PROXMOX_VE_*` из окружения | `molecule/proxmox/tofu/provider.tf` |
| Шифрование state | luminare шифрует state паролем прогона; `proxy3` — нет | `scripts/e2e_local.sh` |
| Ограничение blast radius | `proxy3`: проверка `tofu show -json` — план обязан содержать только `create` одного ресурса; имя по regex `^ansible-test-`; VM ID задаётся явно | `molecule/proxmox/create.yml`, `molecule/proxmox/tofu/variables.tf` |
| SSH host keys | `proxy3`: `StrictHostKeyChecking=no`, `UserKnownHostsFile=/dev/null` только для тестовой ВМ; luminare принимает host key один раз (`accept-new`) и хранит рядом с инвентарём | `create.yml` proxy3; `scripts/render_inventory.py` |
| Утечка портов в тесте | idealista публикует 8123/9000/9019 на `0.0.0.0` | `molecule/default/molecule.yml` |
| Supply chain | luminare: SHA-пины actions, hash-pinned pip, sha256 бинарников; haxwithaxe: RC-версия провайдера | `ci.yml`, `reusable-ci.yml`, `main.tf` |

---

## 6. Применимость к роли `proxy3` (текущее состояние и рекомендации)

### 6.1 Что уже есть в `proxy3` (прямые свидетельства из репозитория)

- `molecule/docker/molecule.yml` — быстрый docker-сценарий (geerlingguy-образ, systemd,
  `test_sequence` с `side_effect → converge` после `idempotence`).
- `molecule/proxmox/molecule.yml` — delegated-сценарий: `driver.name: default`,
  `options.managed: true`, `platforms: [proxy3-test]`, `group_vars.proxy3_test` как единый источник
  портов/клиентов для `converge` и `verify`, `test_sequence` c `side_effect → converge → verify`.
- `molecule/proxmox/create.yml` — цепочка: проверка `tofu` → проверка обязательных `PROXMOX_VE_*`
  (`no_log`) → проверка ключа → проверка свободного VM ID через `cluster/nextid` (с деградацией в
  предупреждение) → `tofu init/validate` → `plan -out` → `tofu show -json` + **assert, что в плане
  только создание `proxmox_virtual_environment_vm.proxy3_test`** → `apply` проверенного плана →
  `tofu output -json` → выбор IPv4 от QEMU Guest Agent с отбрасыванием `127.*` и `169.254.*` →
  `wait_for` → реальный `ssh -o BatchMode=yes …` с ретраями → запись `instance_config.yml` (0600).
- `molecule/proxmox/destroy.yml` — мягкие проверки (работает и после неудачного create), `tofu
  destroy` только в изолированном каталоге `molecule/proxmox/tofu`, **assert пустого `state list`**
  после destroy, удаление plan-файла, очистка instance config (`[]`).
- `molecule/proxmox/cleanup.yml` — остановка 3proxy с `ignore_unreachable: true`, `failed_when: false`,
  чтобы не блокировать destroy.
- `molecule/proxmox/tofu/versions.tf` — `required_version = ">= 1.6.0"`, `bpg/proxmox ~> 0.123.1`
  (закреплено, в отличие от `telmate` RC у haxwithaxe); `vm.tf` — `clone`, `agent.wait_for_ip`,
  `stop_on_destroy = true`, `ignore_changes = [initialization, efi_disk]`.

### 6.2 Сопоставление с лучшими практиками выборки

| Практика | Где взята | Статус в `proxy3` | Комментарий |
|---|---|---|---|
| Plan-gate перед apply (проверка состава плана) | — (уникально для `proxy3`) | ✅ есть | сильнее, чем у haxwithaxe и luminare |
| Проверка свободного VM ID до apply | — | ✅ есть | защита от коллизий на общем стенде |
| Явная проверка пустого state после destroy | — | ✅ есть | у haxwithaxe нет |
| Изолированный каталог state для сценария | haxwithaxe (ephemeral dir) | ✅ есть (`molecule/proxmox/tofu`) | state не пересекается с `tofu/tofu-proxmox-test` |
| `side_effect → converge → verify` | `proxy3` README (осознанное отклонение от ТЗ) | ✅ есть | у haxwithaxe `side_effect` идёт перед `verify` без восстановления |
| Провайдер закреплён по версии | luminare (digest/pin) | ✅ (`~> 0.123.1`) | у haxwithaxe — `3.0.2-rc05` |
| Секреты только из env, `no_log`, без argv | luminare (env + stdin) | ✅ есть | токен в `curl --config -` |
| Двухуровневая идемпотентность (`changed=0` + `tofu plan` без diff) | luminare | ❌ нет | `idempotence` проверяет только Ansible |
| Гарантированный destroy при падении (trap) | luminare | ⚠️ частично | есть `cleanup`, но при жёстком прерывании ВМ останется; README это признаёт |
| Проверка «ничего не осталось» по labels/тегам | luminare | ⚠️ частично | проверяется только пустой state; ВМ без state (например, после сбоя apply) не находится |
| CI для proxmox-сценария | luminare (matrix) | ❌ нет | README: нужны `PROXMOX_VE_*`, прогон локальный |
| Шифрование state | luminare | ❌ нет | state локальный, читаемый |
| Общий конфиг сценариев (`.config/molecule/config.yml`) | luminare | ❌ нет | у `proxy3` два сценария с разными драйверами — выигрыш небольшой |
| Негативные проверки роли в `verify` | luminare | ✅ есть в `proxy3` (неверный пароль, отсутствие пароля в открытом виде) | см. `molecule/proxmox/README.md`, раздел «Проверки в verify.yml» |

### 6.3 Рекомендации (приоритизированные)

1. **CI для proxmox-сценария (сейчас отсутствует).** Минимальный вариант, не требующий Proxmox в
   CI: job, который запускает `molecule syntax --scenario-name proxmox` и `tofu validate` на
   `molecule/proxmox/tofu` при каждом PR; полный `molecule test` — по `workflow_dispatch`/расписанию
   на self-hosted runner с доступом к Proxmox (по образцу матрицы luminare, но с одним job и
   стабильным именем проверки).
2. **Второй уровень идемпотентности.** После `molecule idempotence` добавить шаг
   `tofu plan -detailed-exitcode` в каталоге сценария и падать при коде 2 — так ловится дрейф,
   который Ansible не видит (например, изменение `initialization`/`efi_disk`, скрытое
   `ignore_changes`).
3. **Шифрование state и запрет старта поверх чужого state.** Перенести приём luminare: случайный
   пароль прогона (`TF_VAR_state_passphrase` или `tofu`-encryption) и проверка в `create.yml`, что
   state-файл отсутствует либо пуст (сейчас проверяется только «нет ресурсов» через `state list` —
   этого достаточно, но пароль защищает от чтения чужих данных).
4. **Поиск «осиротевших» ВМ.** Дополнить `create.yml` проверкой ВМ по тегам
   (`tags = ["molecule", "ansible-test", "proxy3"]` уже есть в `vm.tf`) — при наличии ВМ с тем же
   именем/тегом и отсутствии state сценарий должен падать с инструкцией, а не создавать вторую.
5. **Не переходить на `community.general.terraform`** в этом сценарии: shell-out даёт plan-gate и
   точные сообщения об ошибках, а модуль (как видно по haxwithaxe) скрывает состояние за
   `server.changed` и не позволяет провер��ть состав плана до apply. Модуль уместен только для
   простого smoke-сценария без VM ID и плана.
6. **Мелочи:** убрать из `molecule.yml` неиспользуемые ключи `prepare`/`side_effect` файлов, если
   они не заданы; в `molecule/proxmox/README.md` уже описано расхождение `delegated` vs `default` —
   продублировать это в комментарии `molecule.yml` (частично сделано).

---

## 7. Противоречия и расхождения (зафиксированы, не «разрешены» молча)

1. **Схема Molecule допускает `driver.name: delegated`, а плагин зарегистрирован как `default`.**
   `src/molecule/data/molecule.json` содержит `delegated` в enum; `src/molecule/driver/delegated.py`
   задаёт `self._name = "default"`; пользователи сообщают о `Failed to find driver delegated`
   (<https://github.com/ansible/molecule/discussions/4048>). Это внутреннее расхождение Molecule, а
   не ошибка `proxy3`.
2. **haxwithaxe: README против раскладки файлов.** README предписывает `molecule/hello-delegated/*`,
   в репозитории все плейбуки лежат в корне (листинг API) → пример не запускается «из коробки».
3. **haxwithaxe: `molecule_instance` не влияет на имя ВМ.** `create.yml` передаёт переменную в цикле по
   платформам, `main.tf` использует её только в output → мультиплатформенный сценарий создаст одну ВМ
   (инференс из кода, не проверено запуском).
4. **haxwithaxe: ссылка в README сломана** — склеены два URL
   (`…molecule-delegated-tofu-examplhttps://github.com/…-examplee`).
5. **idealista: бейдж Travis против реальности.** README ссылается на `travis-ci.org`, домен выключен
   с июня 2021 (<https://www.travis-ci.com/blog/2021-05-07-orgshutdown/>), `.travis.yml` есть, но
   актуального CI-сигнала нет.
6. **idealista: `verifier.name: ansible`, но проверки выполняет Goss**, скачанный в `verify.yml`.
7. **`community.general.terraform`: `requirements: ["terraform"]` в документации**, при этом
   `binary_path` позволяет указать `tofu`, а чтение версии идёт из поля `terraform_version`, которое
   OpenTofu сохраняет. Формально требование «terraform» не выполняется, практически модуль работает.
8. **luminare: README заявляет «rebuilt by CI on every pull request» для `local`** и одновременно
   «lab/demo/showcase … not applied yet» — не противоречие, но границы применимости важно читать
   буквально: Molecule там не проверяет Proxmox-путь.

---

## 8. Чего не хватает (непроверенное)

- **Ничего не запускалось.** Не выполнялись `molecule`, `tofu`, `ansible-playbook`; все выводы о
  поведении — из чтения кода и документации. Утверждение из `molecule/proxmox/README.md` о падении
  `driver.name: delegated` на Molecule 26.11.1 я не воспроизводил.
- **Точная версия Molecule, на которой проверялись haxwithaxe-примеры**, не указана в репозиториях
  (нет lock-файлов, нет CI). Неясно, проверялся ли `--inventory=/path/to/inventory.yml` из
  `molecule.yml` (заглушка выглядит нерабочей).
- **Нет подтверждения**, что `community.general.terraform` + `tofu` проверялся авторами на
  какой-либо версии коллекции; моё заключение о совместимости имеет статус «средняя уверенность»
  (см. 3.3).
- **Ветка по умолчанию `cisagov/molecule-iam-user-tf-module`** не подтверждена метаданными API в
  этом прогоне; ссылки даны на `develop` по ссылкам внутри README.
- **Не измерялись** время выполнения сценариев и стоимость Proxmox-прогонов; сравнение «docker vs
  proxmox» по скорости не проводилось.
- **`proxy3`:** нет данных, запускался ли когда-либо `molecule test --scenario-name proxmox`
  успешно на текущем стенде (README описывает prerequisites, но не результаты).

---

## 9. Источники

### Оставлены (использованы как первичные)

- `haxwithaxe/molecule-delegated-tofu-example` — <https://github.com/haxwithaxe/molecule-delegated-tofu-example>
  (файлы `molecule.yml`, `create.yml`, `destroy.yml`, `converge.yml`, `verify.yml`, `vars.yml`).
  Единственный в выборке пример delegated + `community.general.terraform`.
- `haxwithaxe/tofu-proxmox-molecule-delegate` — <https://github.com/haxwithaxe/tofu-proxmox-molecule-delegate>
  (`main.tf`, `variables.tf`, ветка `example`). Пример HCL для Proxmox под Molecule.
- `luminare-dev/infra-edge-lab` — <https://github.com/luminare-dev/infra-edge-lab>
  (`.config/molecule/config.yml`, `ansible/roles/docker/molecule/default/*`, `.github/workflows/ci.yml`,
  `reusable-ci.yml`, `e2e-local.yml`, `scripts/e2e_local.sh`, `scripts/check_tofu.sh`,
  `scripts/render_inventory.py`). Лучший пример практик CI/идемпотентности/cleanup.
- `idealista/clickhouse_role` — <https://github.com/idealista/clickhouse_role>
  (`molecule/default/*`, `.travis.yml`). Пример устаревшей модели Molecule 3.x + Goss.
- `cisagov/molecule-iam-user-tf-module` — <https://github.com/cisagov/molecule-iam-user-tf-module>
  (`user.tf`, `locals.tf`, `versions.tf`, `outputs.tf`, `.github/workflows/build.yml`,
  `.pre-commit-config.yaml`). Terraform-модуль для идентичности Molecule-тестов.
- Molecule docs: Configuration <https://docs.ansible.com/projects/molecule/configuration/>,
  Workflow <https://docs.ansible.com/projects/molecule/workflow/>,
  Ansible-native <https://docs.ansible.com/projects/molecule/ansible-native/>.
- Molecule source: `src/molecule/driver/delegated.py`, `src/molecule/driver/base.py`,
  `src/molecule/data/molecule.json`, `src/molecule/model/schema_v3.py`
  (<https://github.com/ansible/molecule>); release v6.0.0
  <https://github.com/ansible/molecule/releases/tag/v6.0.0>; PR #3960
  <https://github.com/ansible/molecule/pull/3960>; issue #3931
  <https://github.com/ansible/molecule/issues/3931>; discussion #4048
  <https://github.com/ansible/molecule/discussions/4048>.
- `community.general.terraform`: документация
  <https://docs.ansible.com/ansible/latest/collections/community/general/terraform_module.html>,
  исходник <https://github.com/ansible-collections/community.general/blob/main/plugins/modules/terraform.py>.
- OpenTofu: `tofu version -json` <https://opentofu.org/docs/cli/commands/version/>, issue #1747
  <https://github.com/opentofu/opentofu/issues/1747>.
- Travis .org shutdown: <https://www.travis-ci.com/blog/2021-05-07-orgshutdown/>.
- Локальные первичные источники роли `proxy3` (рабочая копия репозитория):
  `molecule/proxmox/molecule.yml`, `create.yml`, `destroy.yml`, `cleanup.yml`, `verify.yml`,
  `README.md`, `molecule/proxmox/tofu/{main.tf,vm.tf,variables.tf,outputs.tf,provider.tf,versions.tf}`,
  `molecule/docker/molecule.yml`, `meta/main.yml`.

### Отклонены / понижены в приоритете

- Qiita-статьи 2020 г. о delegated + Terraform (AWS/IBM Cloud) — устаревшие версии (Molecule 3.1.5,
  Terraform 0.13) и другой контекст; использованы только как подтверждение существования паттерна.
- `ansible-ultimate-edition.readthedocs.io` (упражнение «Molecule & Terraform») — вторичный
  учебный материал.
- `helpmetest.com`, `kloudvin.com`, `linkconfig.com`, `computingforgeeks.com` — SEO/блог-контент,
  пересказывающий документацию; не использованы как доказательства.
- `newreleases.io` — только как зеркало changelog v6.0.0b0 (первичный релиз GitHub не содержит
  пункта о переименовании).
- `molecule-iam-user-tf-module` README-таблица `BEGIN_TF_DOCS` — сгенерированный текст, сверялся с
  `.tf`-файлами.

---

## 10. Следующие шаги (если понадобится продолжение)

1. Воспроизвести на локальной машине: `python -c "from molecule import api; print(sorted(api.drivers()))"`
   и `molecule --version` → зафиксировать, под каким именем зарегистрирован delegated-драйвер в
   используемой версии (подтвердит п. 7.1 на текущем стенде).
2. Прогнать `molecule test --scenario-name proxmox` с `-vvv` и сохранить тайминги шагов — получить
   фактические цифры вместо оценок.
3. Проверить `community.general.terraform` с `binary_path: /usr/bin/tofu` на минимальном проекте
   (подтвердить или опровергнуть п. 3.3 и снять статус «средняя уверенность»).
4. Оценить `tofu` state encryption (OpenTofu 1.7+) как замену passphrase-подходу luminare для
   `molecule/proxmox/tofu`.
