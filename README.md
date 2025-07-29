# 🔐 Ansible Windows Password Manager

A powerful, automated Windows password management tool that uses Ansible and WinRM to securely change passwords across multiple Windows servers simultaneously.

![Shell](https://img.shields.io/badge/Shell-100%25-green)
![License](https://img.shields.io/badge/license-MIT-blue)
![Platform](https://img.shields.io/badge/platform-Windows-lightgrey)
![Ansible](https://img.shields.io/badge/Ansible-Compatible-red)

## 🚀 Features

- **Bulk Password Management**: Change passwords across multiple Windows servers simultaneously
- **Multi-Environment Support**: Manage different environments (Production, Pre-production, Test, Development)
- **Interactive Interface**: User-friendly menu-driven interface with colorful output
- **Password Generation**: Automatic generation of secure 12-character passwords with special characters
- **Windows Version Detection**: Auto-detects Windows Server versions (2003-2022)
- **Special Character Support**: Handles complex passwords with special characters (@#*$!%^&)
- **Verification System**: Confirms password changes and updates inventory automatically
- **Comprehensive Logging**: Detailed logs and reports for audit purposes
- **Backup System**: Automatic inventory backups before changes
- **Debug Mode**: Test password changes on individual servers

## 📋 Prerequisites

- **Ansible** installed on the control machine
- **WinRM** configured on target Windows servers
- **OpenSSL** for password generation
- **Bash** shell environment
- Proper network connectivity to target servers

## 🛠️ Installation

1. **Clone the repository:**
   ```bash
   git clone https://github.com/condratiuc/ansible-windows-password-manager.git
   cd ansible-windows-password-manager
   ```

2. **Make the script executable:**
   ```bash
   chmod +x password-manager.sh
   ```

3. **Configure your inventory:**
   ```bash
   cp hosts.yml inventory/hosts.yml
   # Edit inventory/hosts.yml with your server details
   ```

4. **Set up WinRM on Windows servers:**
   ```powershell
   # Run on each Windows server
   winrm quickconfig -y
   winrm set winrm/config/service/auth '@{Basic="true"}'
   winrm set winrm/config/service '@{AllowUnencrypted="true"}'
   ```

## 📁 Project Structure

```
ansible-windows-password-manager/
├── password-manager.sh          # Main script
├── hosts.yml                    # Inventory template
├── inventory/
│   └── hosts.yml               # Your actual inventory
├── reports/
│   ├── history/                # Password change reports
│   └── logs/                   # Detailed operation logs
└── README.md                   # This file
```

## 🎯 Usage

### Basic Usage
```bash
./password-manager.sh
```

### Main Menu Options
1. **Interactive Password Change** - Bulk password changes across environments
2. **Debug Mode** - Test password changes on single servers
3. **View Reports** - Review recent password change activities
4. **Exit** - Close the application

### Interactive Workflow
1. Select domain/environment
2. Choose target servers (all, specific, or exclude mode)
3. Select user account
4. Choose password generation method
5. Review and confirm changes
6. Monitor progress and results

## 🏗️ Inventory Configuration

The script supports a hierarchical inventory structure:

```yaml
all:
  children:
    domain1:
      children:
        domain1_prod:
          hosts:
            server-01:
              ansible_host: 192.168.1.10
              ansible_user: Administrator
              ansible_password: "CurrentPassword"
              # ... other parameters
```

### Supported Environments:
- **domain1, domain2, domain3**: Multi-environment domains (prod/preprod/test)
- **domain4**: Special single environment

## 🔧 Features in Detail

### Password Generation
- 12-character passwords with mixed case, numbers, and special characters
- Unique passwords per server or single password for all servers
- Special character support: `@#*$!%^&`

### Windows Version Support
- Windows Server 2003 to 2022
- Automatic OS detection via WMI and systeminfo
- Version-specific command optimization

### Logging & Reporting
- Timestamped logs in `reports/logs/`
- Summary reports in `reports/history/`
- Current password tracking
- Audit trail for compliance

### Security Features
- Secure password handling in temporary files
- Automatic inventory backups
- Connection verification
- Error handling and rollback capabilities

## 📊 Example Output

```bash
╔════════════════════════════════════════════════╗
║     Windows Password Management System         ║
║          (Unified Version 2.0)                 ║
║     Supports special characters: @#*$!%^&      ║
║     Auto-detects Windows 2003-2022 versions   ║
╚════════════════════════════════════════════════╝

Processing: web-prod-01
Generated password for web-prod-01: Kj8@mP3$nQ2!
Changing password... ✓ Success
   Verifying... ✓ Confirmed

═══════════════════════════════════════
Operation completed!
Successful: 15 servers
Full report: reports/history/change_Administrator_domain1_20241201_143022.txt
═══════════════════════════════════════
```

## 🚨 Important Notes

- **Test First**: Always test in a non-production environment
- **Backup**: Script automatically creates inventory backups
- **Permissions**: Ensure proper WinRM permissions on target servers
- **Network**: Verify network connectivity and firewall rules
- **Ansible User**: When changing the ansible connection user password, inventory is automatically updated

## 🤝 Contributing

1. Fork the repository
2. Create a feature branch (`git checkout -b feature/amazing-feature`)
3. Commit your changes (`git commit -m 'Add amazing feature'`)
4. Push to the branch (`git push origin feature/amazing-feature`)
5. Open a Pull Request

## 📝 License

This project is licensed under the MIT License - see the [LICENSE](LICENSE) file for details.

## 🐛 Issues & Support

If you encounter any issues or have questions:
- Check the [Issues](https://github.com/condratiuc/ansible-windows-password-manager/issues) page
- Create a new issue with detailed information
- Include log files when reporting bugs

## 🔗 Related Projects

- [Ansible Documentation](https://docs.ansible.com/)
- [WinRM Configuration Guide](https://docs.ansible.com/ansible/latest/user_guide/windows_setup.html)
- [Windows Server Management](https://docs.microsoft.com/en-us/windows-server/)

---

**⭐ If this project helped you, please give it a star!**

*Made with ❤️ for Windows Server administrators*
