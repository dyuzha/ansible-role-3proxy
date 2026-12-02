# Тестовая VM для Molecule-сценария proxmox роли proxy3.
# Клон cloud-init шаблона 9002 в пуле Tofu-pull; адрес получается по DHCP
# и читается через QEMU Guest Agent.

resource "proxmox_virtual_environment_vm" "proxy3_test" {
  name        = var.vm_name
  description = var.vm_description
  vm_id       = var.vm_id
  tags        = ["molecule", "molecule-proxmox", "proxy3"]

  node_name = var.node_name
  pool_id   = var.pool_id

  clone {
    vm_id        = var.template_id
    datastore_id = var.datastore_id
  }

  network_device {
    bridge = var.bridge
  }

  agent {
    enabled = true
    timeout = var.agent_wait_timeout

    wait_for_ip {
      ipv4 = true
      ipv6 = false
    }
  }

  stop_on_destroy = true

  lifecycle {
    ignore_changes = [
      # Клон наследует cloud-init drive и EFI-диск шаблона; их пересоздание
      # при каждом apply не нужно.
      initialization,
      efi_disk,
    ]
  }
}
