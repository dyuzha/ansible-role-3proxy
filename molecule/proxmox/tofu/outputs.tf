# Выходы для lifecycle Molecule. Секретов здесь нет: только ID, имя и адреса,
# которые сообщает QEMU Guest Agent.

output "vm_id" {
  description = "VM ID созданной тестовой VM"
  value       = proxmox_virtual_environment_vm.proxy3_test.vm_id
}

output "vm_name" {
  description = "Имя созданной тестовой VM"
  value       = proxmox_virtual_environment_vm.proxy3_test.name
}

output "network_interface_names" {
  description = "Имена сетевых интерфейсов, которые видит QEMU Guest Agent"
  value       = proxmox_virtual_environment_vm.proxy3_test.network_interface_names
}

output "ipv4_addresses" {
  description = "IPv4-адреса по интерфейсам, полученные от QEMU Guest Agent"
  value       = proxmox_virtual_environment_vm.proxy3_test.ipv4_addresses
}

output "ipv6_addresses" {
  description = "IPv6-адреса по интерфейсам, полученные от QEMU Guest Agent"
  value       = proxmox_virtual_environment_vm.proxy3_test.ipv6_addresses
}
