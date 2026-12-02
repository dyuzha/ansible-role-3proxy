# Подключение к Proxmox VE берётся только из переменных окружения:
#   PROXMOX_VE_ENDPOINT, PROXMOX_VE_API_TOKEN, PROXMOX_VE_INSECURE
# Так секрет не попадает ни в файлы конфигурации, ни в аргументы командной
# строки. Проверка обязательных переменных выполняется в molecule/proxmox/create.yml
# до первого обращения к Proxmox.
provider "proxmox" {
  # Локальный Proxmox использует самоподписанный сертификат.
  insecure = true
}
