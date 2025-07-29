#!/bin/bash
VAULT_PASS_FILE="/root/.vault_pass"
# Suppress Python warnings
export PYTHONWARNINGS="ignore:Unverified HTTPS request"
export ANSIBLE_DEPRECATION_WARNINGS=False
export ANSIBLE_LOCALHOST_WARNING=False
export ANSIBLE_INVENTORY_UNPARSED_WARNING=False

# Colors
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
BLUE='\033[0;34m'
PURPLE='\033[0;35m'
NC='\033[0m'

# Create directories if not exists
mkdir -p reports
mkdir -p reports/history
mkdir -p reports/logs

# Function to safely update password in YAML file
update_password_in_yaml() {
    local file=$1
    local server=$2
    local password=$3

    # Create a temporary file for the password
    local temp_pass_file="/tmp/.ansible_pass_$"
    echo -n "$password" > "$temp_pass_file"

    # Use awk with the password from file to avoid escaping issues
    awk -v srv="$server" -v passfile="$temp_pass_file" '
    BEGIN {
        getline pwd < passfile
        close(passfile)
    }
    /^[[:space:]]*'"$server"':/ { in_server=1 }
    in_server && /ansible_password:/ {
        sub(/ansible_password:.*/, "ansible_password: \"" pwd "\"")
        in_server=0
    }
    { print }
    ' "$file" > "$file.tmp"

    local result=$?
    mv "$file.tmp" "$file"
    rm -f "$temp_pass_file"

    return $result
}

# Function to generate 12 character password
generate_password() {
    # Generate exactly 12 characters: letters, numbers and safer special chars
    # Include special chars that work well: @#*+-_$!
    pass=$(openssl rand -base64 9 | tr -d "=+/" | cut -c1-9)
    special=$(echo '@#*$!' | fold -w1 | shuf | head -3 | tr -d '\n')
    password="${pass}${special}"
    echo "$password" | fold -w1 | shuf | tr -d '\n' | cut -c1-12
}

# Function to detect Windows version
detect_windows_version() {
    local server=$1
    local version="unknown"

    # Method 1: Try to get Caption via WMI
    caption=$(ansible -i inventory/hosts.yml $server -m raw -a "cmd.exe /c \"wmic os get Caption /value 2>&1\"" 2>&1 | \
        grep -i "Caption=" | awk -F= '{gsub(/\r/, "", $2); print $2}' | xargs)

    # Method 2: If WMI fails, try systeminfo
    if [ -z "$caption" ] || [[ "$caption" == *"Invalid"* ]]; then
        caption=$(ansible -i inventory/hosts.yml $server -m raw -a "cmd.exe /c \"systeminfo | findstr /B /C:\\\"OS Name\\\"\"" 2>&1 | \
            grep -v "WARNING" | grep -v "cryptography" | awk -F: '{gsub(/\r/, "", $2); print $2}' | xargs)
    fi

    # Method 3: Try ver command for kernel version
    kernel=$(ansible -i inventory/hosts.yml $server -m raw -a "cmd.exe /c \"ver\"" 2>&1 | \
        grep -oE "[0-9]+\.[0-9]+\.[0-9]+" | head -1)

    # Check Caption for version
    if echo "$caption" | grep -i "2022" > /dev/null 2>&1; then
        version="2022"
    elif echo "$caption" | grep -i "2019" > /dev/null 2>&1; then
        version="2019"
    elif echo "$caption" | grep -i "2016" > /dev/null 2>&1; then
        version="2016"
    elif echo "$caption" | grep -i "2012 R2" > /dev/null 2>&1; then
        version="2012r2"
    elif echo "$caption" | grep -i "2012" > /dev/null 2>&1 && ! echo "$caption" | grep -i "R2" > /dev/null 2>&1; then
        version="2012"
    elif echo "$caption" | grep -i "2008 R2" > /dev/null 2>&1; then
        version="2008r2"
    elif echo "$caption" | grep -i "2008" > /dev/null 2>&1 && ! echo "$caption" | grep -i "R2" > /dev/null 2>&1; then
        version="2008"
    elif echo "$caption" | grep -i "2003" > /dev/null 2>&1; then
        version="2003"
    elif [ ! -z "$kernel" ]; then
        # If Caption failed, use kernel version
        if [[ "$kernel" =~ ^10\.0 ]]; then
            build=$(echo "$kernel" | cut -d'.' -f3)
            if [ "$build" -ge "20348" ]; then
                version="2022"
            elif [ "$build" -ge "17763" ]; then
                version="2019"
            else
                version="2016"
            fi
        elif [[ "$kernel" =~ ^6\.3 ]]; then
            version="2012r2"
        elif [[ "$kernel" =~ ^6\.2 ]]; then
            version="2012"
        elif [[ "$kernel" =~ ^6\.1 ]]; then
            version="2008r2"
        elif [[ "$kernel" =~ ^6\.0 ]]; then
            version="2008"
        elif [[ "$kernel" =~ ^5\.2 ]]; then
            version="2003"
        fi
    fi

    echo "$version"
}

# Function to write to log
write_log() {
    local message=$1
    local log_file=$2
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $message" >> "$log_file"
}

# Function to verify password change
verify_password_change() {
    local server=$1
    local username=$2
    local new_password=$3
    local log_file=$4

    write_log "Verifying password change for $username on $server..." "$log_file"

    # Method 1: Try direct connection test without modifying inventory
    # Get current server details from inventory
    local ansible_host=$(grep -A10 "^[[:space:]]*$server:" inventory/hosts.yml | grep "ansible_host:" | awk '{print $2}' | head -1)
    local ansible_user=$(grep -A10 "^[[:space:]]*$server:" inventory/hosts.yml | grep "ansible_user:" | awk '{print $2}' | head -1)
    local ansible_port=$(grep -A10 "^[[:space:]]*$server:" inventory/hosts.yml | grep "ansible_port:" | awk '{print $2}' | head -1)

    # Default port if not specified
    if [ -z "$ansible_port" ]; then
        ansible_port="5986"
    fi

    # If we changed the password for the ansible user, try to verify
    if [ "$ansible_user" == "$username" ]; then
        write_log "Testing connection with new password for ansible user..." "$log_file"

        # Create a minimal test inventory in memory
        local test_inventory="
all:
  hosts:
    $server:
      ansible_host: $ansible_host
      ansible_user: $ansible_user
      ansible_password: \"$new_password\"
      ansible_port: $ansible_port
      ansible_connection: winrm
      ansible_winrm_transport: basic
      ansible_winrm_server_cert_validation: ignore"

        # Write to temporary file
        local temp_inventory="/tmp/verify_inventory_$.yml"
        echo "$test_inventory" > "$temp_inventory"

        # Try to connect with new password
        if ansible -i "$temp_inventory" $server -m raw -a "cmd.exe /c echo VERIFY_OK" 2>&1 | grep -q "VERIFY_OK"; then
            write_log "✓ Verification successful - password was changed" "$log_file"
            rm -f "$temp_inventory"
            return 0
        else
            write_log "✗ Verification failed - could not connect with new password" "$log_file"
            rm -f "$temp_inventory"
            return 1
        fi
    else
        # For non-ansible users, we can't directly verify, but we can check if the command succeeded
        write_log "Cannot directly verify password for non-ansible user '$username'" "$log_file"
        write_log "Password change command reported success" "$log_file"
        return 2  # Return 2 to indicate "cannot verify but command succeeded"
    fi
}

# Function to change password - CRITICAL FIX: Use the EXACT method from fix_special_chars.sh
change_password_for_server() {
    local server=$1
    local username=$2
    local password=$3
    local windows_version=$4
    local log_file=$5

    write_log "Changing password for $username on $server (Windows $windows_version)" "$log_file"
    write_log "Password contains special characters: $(echo "$password" | grep -o '[^a-zA-Z0-9]' | tr -d '\n')" "$log_file"

    # Use the EXACT command that works in fix_special_chars.sh
    # CRITICAL: Use double quotes around password and cmd.exe /c wrapper
    local cmd="cmd.exe /c net user $username \"$password\""
    write_log "Executing command: $cmd" "$log_file"

    result=$(ansible -i inventory/hosts.yml $server -m raw -a "$cmd" 2>&1)

    # Log the full result for debugging
    write_log "Raw command output: $(echo "$result" | tr '\n' ' ')" "$log_file"

    # Check for success in multiple languages
    if echo "$result" | grep -q "The command completed successfully\|успешно\|command completed"; then
        write_log "✓ Password changed successfully" "$log_file"
        return 0
    else
        write_log "✗ Failed to change password" "$log_file"
        write_log "Error output: $result" "$log_file"
        return 1
    fi
}

# Function to show password as you type
read_password_with_echo() {
    local password
    local password_confirm

    echo -n "Enter new password: "
    read password
    echo -e "Password entered: ${YELLOW}$password${NC}"
    read -p "Confirm password: " password_confirm

    if [ "$password" != "$password_confirm" ]; then
        echo -e "${RED}Passwords do not match!${NC}"
        return 1
    fi
    echo "$password"
}

# Function to get users from a server
get_server_users() {
    local server=$1

    # Use net user command and capture only the user list part
    raw_output=$(ansible -i inventory/hosts.yml $server -m raw -a "cmd.exe /c \"net user\"" 2>&1)

    # Check if command was successful
    if ! echo "$raw_output" | grep -q "User accounts for\\|The command completed successfully"; then
        return 1
    fi

    # Extract users
    users=$(echo "$raw_output" | \
        awk '/User accounts for/,/The command completed/ {
            if (!/User accounts for/ && !/The command completed/ && !/^---/ && NF) {
                gsub(/\r/, "");
                for(i=1; i<=NF; i++) {
                    if ($i ~ /^[A-Za-z0-9][A-Za-z0-9._-]*$/) print $i
                }
            }
        }' | sort | uniq)

    if [ -z "$users" ]; then
        return 1
    fi

    echo "$users"
    return 0
}

# Debug mode function for testing password changes
debug_password_change() {
    echo -e "${BLUE}=== Debug Password Change Test ===${NC}"
    echo ""

    # Get server details
    echo -n "Enter server name: "
    read server

    echo -n "Enter username to change password: "
    read username

    echo -n "Enter new password: "
    read password

    echo ""
    echo -e "${YELLOW}Testing password change with special characters...${NC}"
    echo -e "Password: ${YELLOW}$password${NC}"
    echo -e "Special chars detected: ${RED}$(echo "$password" | grep -o '[^a-zA-Z0-9]' | tr -d '\n')${NC}"
    echo ""

    # Create a temporary log file for debug
    debug_log="/tmp/debug_password_$.log"

    # Get Windows version
    echo -e "${BLUE}1. Detecting Windows version...${NC}"
    version=$(detect_windows_version $server)
    echo "Windows version: $version"

    # Test current connection
    echo ""
    echo -e "${BLUE}2. Testing current connection...${NC}"
    ansible -i inventory/hosts.yml $server -m win_ping 2>&1 | grep -E "SUCCESS|FAILED|ping|pong"

    # Test the password change
    echo ""
    echo -e "${BLUE}3. Testing password change...${NC}"
    echo "Command: net user $username \"$password\""
    if change_password_for_server "$server" "$username" "$password" "$version" "$debug_log"; then
        echo -e "${GREEN}✓ Password change command succeeded${NC}"

        # Check if we need to update inventory
        ansible_user=$(grep -A10 "^[[:space:]]*$server:" inventory/hosts.yml | grep "ansible_user:" | awk '{print $2}' | head -1)
        if [ "$ansible_user" == "$username" ]; then
            echo ""
            echo -e "${YELLOW}Updating inventory for ansible user...${NC}"
            backup_file="inventory/hosts.yml.backup.$(date +%Y%m%d_%H%M%S)"
            cp inventory/hosts.yml "$backup_file"
            update_password_in_yaml "inventory/hosts.yml" "$server" "$password"
            echo -e "${GREEN}Inventory updated (backup: $backup_file)${NC}"
        fi

        # Test connection with new password
        echo ""
        echo -e "${BLUE}4. Testing connection with new password...${NC}"
        ansible -i inventory/hosts.yml $server -m win_ping 2>&1 | grep -E "SUCCESS|FAILED|ping|pong"

        # Test verification
        echo ""
        echo -e "${BLUE}5. Running formal verification...${NC}"
        verify_result=$(verify_password_change "$server" "$username" "$password" "$debug_log")
        verify_code=$?
        if [ $verify_code -eq 0 ]; then
            echo -e "${GREEN}✓ Password verified successfully!${NC}"
        elif [ $verify_code -eq 2 ]; then
            echo -e "${YELLOW}✓ Success (non-ansible user - cannot verify directly)${NC}"
        else
            echo -e "${YELLOW}⚠ Could not verify password${NC}"
        fi
    else
        echo -e "${RED}✗ Password change failed${NC}"
        echo "Check log: $debug_log"
    fi

    # Check user status
    echo ""
    echo -e "${BLUE}6. Checking user account status...${NC}"
    ansible -i inventory/hosts.yml $server -m raw -a "cmd.exe /c net user $username" 2>&1 | grep -E "Account active|Password last set|Password expires|Last logon" | head -10

    echo ""
    echo -e "${PURPLE}Debug log saved to: $debug_log${NC}"
    echo "Press Enter to continue..."
    read
}

# Main interactive password change function
change_password_interactive() {
    clear
    echo -e "${BLUE}=== Interactive Password Change ===${NC}"
    echo ""

    # Step 1: Select domain
    echo -e "${YELLOW}Step 1: Select domain${NC}"
    echo "1) Domain 1"
    echo "2) Domain 2"
    echo "3) Domain 3"
    echo "4) Domain 4"
    echo -n "Choice (1-4): "
    read domain_choice

    case $domain_choice in
        1) domain="Domain 1" ;;
        2) domain="Domain 2" ;;
        3) domain="Domain 3" ;;
        4) domain="Domain 4" ;;
        *)
            echo -e "${RED}Invalid choice. Exiting.${NC}"
            sleep 2
            return
            ;;
    esac

    echo -e "Selected domain: ${GREEN}$domain${NC}"
    echo ""

    # Step 2: Select environment (not for Domain 4)
    if [ "$domain" != "Domain 4" ]; then
        echo -e "${YELLOW}Step 2: Select environment${NC}"
        echo "1) Production (prod)"
        echo "2) Pre-production (preprod)"
        echo "3) Test"
        echo -n "Choice (1-3): "
        read env_choice

        case $env_choice in
            1) env="prod" ;;
            2) env="preprod" ;;
            3) env="test" ;;
            *)
                echo -e "${RED}Invalid choice. Using test as default.${NC}"
                env="test"
                ;;
        esac

        echo -e "Selected environment: ${GREEN}$env${NC}"
    else
        env=""
    fi
    echo ""

    # Step 3: Get available servers
    echo -e "${YELLOW}Step 3: Getting available servers...${NC}"

    if [ "$domain" == "Domain 4" ]; then
        available_servers=$(ansible -i inventory/hosts.yml Domain 4 --list-hosts 2>/dev/null | grep -v "hosts" | xargs)
    else
        available_servers=$(ansible -i inventory/hosts.yml "${domain}_${env}" --list-hosts 2>/dev/null | grep -v "hosts" | xargs)
    fi

    if [ -z "$available_servers" ]; then
        echo -e "${RED}No servers found for ${domain}_${env}${NC}"
        echo "Press Enter to continue..."
        read
        return
    fi

    # Convert to array
    IFS=' ' read -ra SERVERS_ARRAY <<< "$available_servers"

    echo -e "${GREEN}Available servers:${NC}"
    i=1
    for server in "${SERVERS_ARRAY[@]}"; do
        echo "$i) $server"
        ((i++))
    done
    echo ""

    # Step 4: Select specific servers or all
    echo -e "${YELLOW}Step 4: Select servers${NC}"
    echo "1) All servers (${#SERVERS_ARRAY[@]} servers)"
    echo "2) Select specific servers to INCLUDE"
    echo "3) All servers EXCEPT specified ones (exclude mode)"
    echo -n "Choice (1-3): "
    read server_choice

    selected_servers=""

    if [ "$server_choice" == "2" ]; then
        echo -e "${GREEN}INCLUDE MODE: Enter server numbers to include${NC}"
        echo "Format: individual numbers (1 3 5) or ranges (1-5 10-15) or both"
        echo -n "Include servers: "
        read selection_input

        # Parse the input for both individual numbers and ranges
        for item in $selection_input; do
            if [[ "$item" =~ ^([0-9]+)-([0-9]+)$ ]]; then
                # It's a range
                start="${BASH_REMATCH[1]}"
                end="${BASH_REMATCH[2]}"
                for ((i=$start; i<=$end; i++)); do
                    if [ "$i" -ge 1 ] && [ "$i" -le "${#SERVERS_ARRAY[@]}" ]; then
                        idx=$((i-1))
                        selected_servers="$selected_servers ${SERVERS_ARRAY[$idx]}"
                    fi
                done
            elif [[ "$item" =~ ^[0-9]+$ ]]; then
                # It's a single number
                if [ "$item" -ge 1 ] && [ "$item" -le "${#SERVERS_ARRAY[@]}" ]; then
                    idx=$((item-1))
                    selected_servers="$selected_servers ${SERVERS_ARRAY[$idx]}"
                fi
            fi
        done

        # Remove duplicates
        selected_servers=$(echo $selected_servers | tr ' ' '\n' | sort -u | tr '\n' ' ')
        selected_servers=$(echo $selected_servers | xargs)

    elif [ "$server_choice" == "3" ]; then
        echo -e "${RED}EXCLUDE MODE: Enter server numbers to exclude${NC}"
        echo "Format: individual numbers (53 64 23) or ranges (10-20 30-40) or both"
        echo "Example: '3 5 10-15 25' will exclude servers 3, 5, 10 through 15, and 25"
        echo -n "Exclude servers: "
        read exclusion_input

        # Start with all servers
        selected_servers="$available_servers"
        excluded_servers=""

        # Parse the exclusion input
        for item in $exclusion_input; do
            if [[ "$item" =~ ^([0-9]+)-([0-9]+)$ ]]; then
                # It's a range
                start="${BASH_REMATCH[1]}"
                end="${BASH_REMATCH[2]}"
                for ((i=$start; i<=$end; i++)); do
                    if [ "$i" -ge 1 ] && [ "$i" -le "${#SERVERS_ARRAY[@]}" ]; then
                        idx=$((i-1))
                        excluded_servers="$excluded_servers ${SERVERS_ARRAY[$idx]}"
                    fi
                done
            elif [[ "$item" =~ ^[0-9]+$ ]]; then
                # It's a single number
                if [ "$item" -ge 1 ] && [ "$item" -le "${#SERVERS_ARRAY[@]}" ]; then
                    idx=$((item-1))
                    excluded_servers="$excluded_servers ${SERVERS_ARRAY[$idx]}"
                fi
            fi
        done

        # Remove excluded servers from selected_servers
        for server_to_exclude in $excluded_servers; do
            selected_servers=$(echo "$selected_servers" | tr ' ' '\n' | grep -v "^${server_to_exclude}$" | tr '\n' ' ')
        done

        selected_servers=$(echo $selected_servers | xargs)

        # Show exclusion summary
        excluded_count=$(echo $excluded_servers | wc -w)
        remaining_count=$(echo $selected_servers | wc -w)
        echo ""
        echo -e "${RED}Excluded $excluded_count servers${NC}"
        echo -e "${GREEN}Remaining servers: $remaining_count${NC}"

        # Optionally show excluded servers
        if [ $excluded_count -le 20 ]; then
            echo -e "${YELLOW}Excluded servers:${NC}"
            for srv in $excluded_servers; do
                echo "  - $srv"
            done
        fi
    else
        selected_servers="$available_servers"
    fi

    if [ -z "$selected_servers" ]; then
        echo -e "${RED}No servers selected${NC}"
        echo "Press Enter to continue..."
        read
        return
    fi

    echo -e "${GREEN}Selected servers:${NC} $selected_servers"
    echo ""

    # Step 5: Select user
    echo -e "${YELLOW}Step 5: Select user${NC}"
    echo "1) Check users on first selected server"
    echo "2) Select from common Windows users"
    echo "3) Enter username manually"
    echo -n "Choice (1-3): "
    read user_choice

    if [ "$user_choice" == "1" ]; then
        first_server=$(echo $selected_servers | cut -d' ' -f1)
        echo ""
        echo -e "${YELLOW}Getting users from $first_server...${NC}"

        users=$(get_server_users $first_server)
        if [ $? -ne 0 ] || [ -z "$users" ]; then
            echo -e "${YELLOW}Using common Windows users:${NC}"
            users="Administrator Admin ansible user1 user2"
            echo "$users" | tr ' ' '\n' | nl -w2 -s') '
        else
            echo -e "${GREEN}Available users:${NC}"
            echo "$users" | nl -w2 -s') '
        fi

        echo ""
        echo -n "Select user number (or enter username manually): "
        read user_selection

        if [[ "$user_selection" =~ ^[0-9]+$ ]]; then
            target_user=$(echo "$users" | tr ' ' '\n' | awk -v sel="$user_selection" 'NR==sel {print}')
        else
            target_user="$user_selection"
        fi
    elif [ "$user_choice" == "2" ]; then
        users="Administrator Admin ansible user1 user2"
        echo ""
        echo -e "${GREEN}Common Windows users:${NC}"
        echo "$users" | tr ' ' '\n' | nl -w2 -s') '
        echo ""
        echo -n "Select user number (or enter username manually): "
        read user_selection

        if [[ "$user_selection" =~ ^[0-9]+$ ]]; then
            target_user=$(echo "$users" | tr ' ' '\n' | awk -v sel="$user_selection" 'NR==sel {print}')
        else
            target_user="$user_selection"
        fi
    else
        echo -n "Enter username: "
        read target_user
    fi

    if [ -z "$target_user" ]; then
        echo -e "${RED}No user selected${NC}"
        echo "Press Enter to continue..."
        read
        return
    fi

    echo -e "${GREEN}Selected user: $target_user${NC}"
    echo ""

    # Step 6: Verify user exists on all selected servers
    echo -e "${YELLOW}Step 6: Verifying user exists on selected servers...${NC}"

    servers_with_user=""
    servers_without_user=""

    for server in $selected_servers; do
        echo -n "Checking $server... "

        # Use net user for all Windows versions
        user_check=$(ansible -i inventory/hosts.yml $server -m raw \
            -a "cmd.exe /c \"net user $target_user 2>&1\"" 2>&1)

        # Check if user exists
        if echo "$user_check" | grep -E "User name|Username|Account active|Local Group|Global Group" > /dev/null 2>&1; then
            echo -e "${GREEN}User exists${NC}"
            servers_with_user="$servers_with_user $server"
        else
            echo -e "${RED}User not found${NC}"
            servers_without_user="$servers_without_user $server"
        fi
    done

    if [ -z "$servers_with_user" ]; then
        echo -e "${RED}User $target_user not found on any selected server${NC}"
        echo "Press Enter to continue..."
        read
        return
    fi

    if [ ! -z "$servers_without_user" ]; then
        echo ""
        echo -e "${YELLOW}Warning: User not found on some servers${NC}"
        echo -e "${RED}Missing on:${NC}$servers_without_user"
        echo ""
        read -p "Continue with servers where user exists? (yes/no): " continue_choice
        if [ "$continue_choice" != "yes" ]; then
            return
        fi
        selected_servers="$servers_with_user"
    fi
    echo ""

    # Check if trying to change password for current connection user
    echo -e "${YELLOW}Checking connection user...${NC}"

    for server in $selected_servers; do
        ansible_user=$(grep -A10 "^[[:space:]]*$server:" inventory/hosts.yml | grep "ansible_user:" | awk '{print $2}' | head -1)

        if [ "$ansible_user" == "$target_user" ]; then
            echo -e "${RED}WARNING: You are trying to change password for user '$target_user' on $server${NC}"
            echo -e "${RED}This is the same user used for Ansible connection!${NC}"
            echo -e "${YELLOW}After changing the password, inventory will be automatically updated.${NC}"
        fi
    done
    echo ""

    # Step 7: Password generation method
    echo -e "${YELLOW}Step 7: Password generation${NC}"
    echo "1) Generate random password (12 characters) - unique per server"
    echo "2) Enter custom password (supports special characters: @#*$!%^&)"
    echo -n "Choice (1-2): "
    read pass_choice

    password_mode=""
    single_password=""

    case $pass_choice in
        1)
            password_mode="unique"
            echo -e "${GREEN}Will generate unique password for each server${NC}"
            ;;
        2)
            password_mode="custom"
            echo ""
            single_password=$(read_password_with_echo)
            if [ $? -ne 0 ]; then
                echo -e "${RED}Password selection cancelled${NC}"
                echo "Press Enter to continue..."
                read
                return
            fi
            ;;
        *)
            echo -e "${RED}Invalid choice${NC}"
            return
            ;;
    esac

    # Detect Windows versions for selected servers
    echo ""
    echo -e "${YELLOW}Detecting Windows versions...${NC}"
    declare -A server_versions

    for server in $selected_servers; do
        echo -n "Checking $server... "
        version=$(detect_windows_version $server)
        server_versions[$server]=$version
        echo -e "${GREEN}Windows Server $version${NC}"
    done

    # Confirmation
    echo ""
    echo -e "${PURPLE}═══════════════════════════════════════${NC}"
    echo -e "${YELLOW}Summary:${NC}"
    echo "User: $target_user"
    echo "Domain: $domain"
    [ "$domain" != "Domain 4" ] && echo "Environment: $env"
    echo "Password mode: $password_mode"
    [ "$password_mode" == "custom" ] && echo "Password: $single_password"
    echo "Servers ($(echo $selected_servers | wc -w)):"
    for server in $selected_servers; do
        echo "  - $server (Windows ${server_versions[$server]})"
    done
    echo -e "${PURPLE}═══════════════════════════════════════${NC}"
    echo ""
    read -p "Proceed with password change? (yes/no): " confirm

    if [ "$confirm" != "yes" ]; then
        echo "Operation cancelled"
        echo "Press Enter to continue..."
        read
        return
    fi

    # Execute password change
    echo ""
    echo -e "${YELLOW}Changing passwords...${NC}"
    timestamp=$(date +"%Y%m%d_%H%M%S")
    date_readable=$(date +"%Y-%m-%d %H:%M:%S")
    report_file="reports/history/change_${target_user}_${domain}_${env}_${timestamp}.txt"
    log_file="reports/logs/change_${target_user}_${domain}_${env}_${timestamp}.log"

    # Initialize log file
    write_log "========================================" "$log_file"
    write_log "PASSWORD CHANGE SESSION STARTED" "$log_file"
    write_log "========================================" "$log_file"
    write_log "Date/Time: $date_readable" "$log_file"
    write_log "User: $target_user" "$log_file"
    write_log "Domain: $domain" "$log_file"
    write_log "Environment: ${env:-N/A}" "$log_file"
    write_log "Password Mode: $password_mode" "$log_file"
    write_log "Script Version: 2.0 (Unified)" "$log_file"
    write_log "========================================" "$log_file"

    # Create report header
    cat > "$report_file" << HEADER
========================================
Password Change Report
========================================
Date: $date_readable
User: $target_user
Domain: $domain
Environment: ${env:-N/A}
Password Mode: $password_mode
Script Version: 2.0 (Unified)
========================================

Results:
HEADER

    # Process each server
    success_count=0
    fail_count=0

    for server in $selected_servers; do
        echo ""
        echo -e "${YELLOW}Processing: $server${NC}"
        write_log "" "$log_file"
        write_log "========================================" "$log_file"
        write_log "PROCESSING SERVER: $server" "$log_file"
        write_log "========================================" "$log_file"

        # Generate password if unique mode
        if [ "$password_mode" == "unique" ]; then
            server_password=$(generate_password)
            write_log "Generated password: $server_password" "$log_file"
            echo -e "${GREEN}Generated password for $server: ${YELLOW}$server_password${NC}"
        else
            server_password="$single_password"
            write_log "Using custom password with special chars: $(echo "$server_password" | grep -o '[^a-zA-Z0-9]' | tr -d '\n')" "$log_file"
        fi

        # Get server IP
        server_ip=$(grep -A5 "^[[:space:]]*$server:" inventory/hosts.yml | grep "ansible_host:" | awk '{print $2}' | head -1)
        if [ -z "$server_ip" ]; then
            server_ip="Unknown"
        fi
        write_log "Server IP: $server_ip" "$log_file"

        # Get Windows version
        windows_version=${server_versions[$server]}
        write_log "Windows version: $windows_version" "$log_file"

        # Execute password change
        echo -n "Changing password... "

        if change_password_for_server "$server" "$target_user" "$server_password" "$windows_version" "$log_file"; then
            echo -e "${GREEN}✓ Success${NC}"
            write_log "PASSWORD CHANGE RESULT: SUCCESS" "$log_file"

            # Verify the password change
            echo -n "   Verifying... "
            verify_result=$(verify_password_change "$server" "$target_user" "$server_password" "$log_file")
            verify_code=$?

            if [ $verify_code -eq 0 ]; then
                echo -e "${GREEN}✓ Confirmed${NC}"
                write_log "VERIFICATION RESULT: CONFIRMED" "$log_file"
                echo "✓ $server ($server_ip) - SUCCESS - Password: $server_password - Windows: $windows_version - VERIFIED" >> "$report_file"
            elif [ $verify_code -eq 2 ]; then
                echo -e "${YELLOW}✓ Success (non-ansible user)${NC}"
                write_log "VERIFICATION RESULT: SUCCESS (Cannot verify non-ansible user)" "$log_file"
                echo "✓ $server ($server_ip) - SUCCESS - Password: $server_password - Windows: $windows_version" >> "$report_file"
            else
                echo -e "${YELLOW}⚠ Cannot verify${NC}"
                write_log "VERIFICATION RESULT: CANNOT VERIFY" "$log_file"
                echo "✓ $server ($server_ip) - SUCCESS - Password: $server_password - Windows: $windows_version - NOT VERIFIED" >> "$report_file"
            fi

            ((success_count++))

            # Check if we changed password for ansible connection user
            ansible_user=$(grep -A10 "^[[:space:]]*$server:" inventory/hosts.yml | grep "ansible_user:" | awk '{print $2}' | head -1)

            write_log "Checking if we need to update inventory (ansible_user: $ansible_user, target_user: $target_user)" "$log_file"

            if [ "$ansible_user" == "$target_user" ]; then
                echo -e "${YELLOW}   Note: Updating inventory for Ansible connection user${NC}"

                # Backup inventory
                backup_file="inventory/hosts.yml.backup.$(date +%Y%m%d_%H%M%S)"
                cp inventory/hosts.yml "$backup_file"
                write_log "Created inventory backup: $backup_file" "$log_file"

                # Update password in inventory
                if update_password_in_yaml "inventory/hosts.yml" "$server" "$server_password"; then
                    echo -e "${GREEN}   Inventory updated${NC}"
                    write_log "Inventory updated with new password" "$log_file"
                else
                    echo -e "${RED}   Failed to update inventory${NC}"
                    write_log "Failed to update inventory" "$log_file"
                fi
            fi
        else
            echo -e "${RED}✗ Failed${NC}"
            write_log "PASSWORD CHANGE RESULT: FAILED" "$log_file"
            echo "✗ $server ($server_ip) - FAILED - Windows: $windows_version" >> "$report_file"
            ((fail_count++))
        fi

        write_log "========================================" "$log_file"
    done

    # Report summary
    cat >> "$report_file" << SUMMARY

========================================
Summary:
Total servers: $(echo $selected_servers | wc -w)
Successful: $success_count
Failed: $fail_count
========================================
SUMMARY

    write_log "========================================" "$log_file"
    write_log "Session completed" "$log_file"
    write_log "Total servers: $(echo $selected_servers | wc -w)" "$log_file"
    write_log "Successful: $success_count" "$log_file"
    write_log "Failed: $fail_count" "$log_file"
    write_log "========================================" "$log_file"

    chmod 600 "$report_file"
    chmod 600 "$log_file"

    # Create current passwords file
    if [ $success_count -gt 0 ]; then
        current_file="reports/${target_user}_current_passwords.txt"
        echo "User: $target_user" > "$current_file"
        echo "Last Updated: $date_readable" >> "$current_file"
        echo "========================================" >> "$current_file"
        grep "SUCCESS - Password:" "$report_file" | while read line; do
            server=$(echo "$line" | awk '{print $2}')
            ip=$(echo "$line" | grep -oP '\(\K[0-9.]+(?=\))' || echo "Unknown")
            password=$(echo "$line" | grep -oP 'Password: \K[^-]*' | xargs)
            windows=$(echo "$line" | grep -oP 'Windows: \K[^-]*' | xargs)
            echo "$server ($ip) = $password [Windows $windows]" >> "$current_file"
        done
        chmod 600 "$current_file"
    fi

    echo ""
    echo -e "${GREEN}════════════════════════════════════════${NC}"
    echo -e "${GREEN}Operation completed!${NC}"
    echo -e "${GREEN}Successful: $success_count servers${NC}"
    [ $fail_count -gt 0 ] && echo -e "${RED}Failed: $fail_count servers${NC}"
    echo -e "${GREEN}Full report: $report_file${NC}"
    [ $success_count -gt 0 ] && echo -e "${GREEN}Current passwords: reports/${target_user}_current_passwords.txt${NC}"
    echo -e "${GREEN}════════════════════════════════════════${NC}"
    echo ""
    echo "Press Enter to continue..."
    read
}

# Main menu
show_menu() {
    clear
    echo -e "${BLUE}╔════════════════════════════════════════════════╗${NC}"
    echo -e "${BLUE}║     Windows Password Management System         ║${NC}"
    echo -e "${BLUE}║          (Unified Version 2.0)                 ║${NC}"
    echo -e "${BLUE}║     Supports special characters: @#*$!%^&      ║${NC}"
    echo -e "${BLUE}║     Auto-detects Windows 2003-2022 versions   ║${NC}"
    echo -e "${BLUE}╚════════════════════════════════════════════════╝${NC}"
    echo ""
    echo -e "${YELLOW}Main Menu:${NC}"
    echo "1) Change passwords (Interactive mode)"
    echo "2) Debug password change (Test single server)"
    echo "3) View recent reports"
    echo "4) Exit"
    echo ""
    echo -n "Select option (1-4): "
}

# View reports function
view_reports() {
    clear
    echo -e "${BLUE}=== Recent Password Change Reports ===${NC}"
    echo ""

    if [ ! -d "reports/history" ] || [ -z "$(ls -A reports/history 2>/dev/null)" ]; then
        echo -e "${YELLOW}No reports found${NC}"
        echo ""
        echo "Press Enter to continue..."
        read
        return
    fi

    # List last 20 reports
    echo -e "${GREEN}Recent reports:${NC}"
    ls -lt reports/history/*.txt 2>/dev/null | head -20 | awk '{print NR") " $9}' | sed 's|reports/history/||'
    echo ""
    echo -n "Select report number to view (or Enter to go back): "
    read selection

    if [[ "$selection" =~ ^[0-9]+$ ]] && [ "$selection" -ge 1 ] && [ "$selection" -le 20 ]; then
        report=$(ls -lt reports/history/*.txt 2>/dev/null | head -20 | awk -v sel="$selection" 'NR==sel {print $9}')
        if [ -f "$report" ]; then
            clear
            cat "$report"
            echo ""
            echo "Press Enter to continue..."
            read
        fi
    fi
}

# Main loop
while true; do
    show_menu
    read choice

    case $choice in
        1)
            change_password_interactive
            ;;
        2)
            debug_password_change
            ;;
        3)
            view_reports
            ;;
        4)
            echo ""
            echo -e "${GREEN}Goodbye!${NC}"
            exit 0
            ;;
        *)
            echo -e "${RED}Invalid option${NC}"
            sleep 1
            ;;
    esac
done

