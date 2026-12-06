#!/usr/bin/env bash
# Windows build VM for Build-Iso.ps1 (QEMU/KVM, headless, SSH on 127.0.0.1:2222).
#
#   build-vm.sh install WINDOWS.iso   new base image: unattended Windows + OpenSSH + ADK (~40 min)
#   build-vm.sh provision             re-run install's ADK step on the running new base VM
#   build-vm.sh save-base DIR         compressed, read-only copy of the base (e.g. on UwU)
#   build-vm.sh restore-base DIR      bring that copy back after a reinstall
#   build-vm.sh start                 boot a throwaway overlay of the base, plus a scratch disk B:
#   build-vm.sh stop                  shut down and delete the overlay and scratch disk
#   build-vm.sh ssh|ps|scp ARGS...    talk to the running VM (ps runs a PowerShell script)
#   build-vm.sh iso VERSION DEST      build sh1m3ji-VERSION.iso from the tracked files into DEST
#
# State lives in artifacts/windows/vm/build (ignored, and excluded from the backup). The base is
# only written by `install`; builds run on an overlay, so the copy on UwU never goes stale.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../../.." && pwd)
state="$repo/artifacts/windows/vm/build"
inputs="$repo/artifacts/windows/inputs"
caller=$PWD
abs() { case $1 in /*) printf %s "$1" ;; *) printf %s "$caller/$1" ;; esac; }
mkdir -p "$state"
cd "$state"

qemu() { nix build --no-link --print-out-paths --inputs-from "$repo" nixpkgs#qemu_kvm 2>/dev/null; }
sshopts=(-o BatchMode=yes -o StrictHostKeyChecking=no -o "UserKnownHostsFile=$state/known_hosts"
         -o ConnectTimeout=10 -o LogLevel=ERROR -i "$state/id_vm")
vm_ssh() { ssh "${sshopts[@]}" -p 2222 Rin@127.0.0.1 "$@"; }
vm_scp() { scp -q "${sshopts[@]}" -P 2222 "$@"; }
vm_ps() {
    # The script goes over base64 UTF-16LE, so no quoting survives the trip to cmd/PowerShell.
    local encoded
    encoded=$(printf '%s' "$1" | iconv -t UTF-16LE | base64 -w0)
    vm_ssh "powershell -NoProfile -ExecutionPolicy Bypass -EncodedCommand $encoded" 2>&1 |
        grep -a -v -e '#< CLIXML' -e '^<Objs' | tr -d '\r'
}
running() { [ -f qemu.pid ] && kill -0 "$(cat qemu.pid)" 2>/dev/null; }
wait_ssh() {
    for _ in $(seq 1 "${1:-120}"); do
        vm_ssh 'echo up' 2>/dev/null | grep -q up && return 0
        running || { echo "the VM stopped; see $state/qemu.log" >&2; return 1; }
        timeout 10 tail -f /dev/null || true
    done
    echo "no SSH after waiting; see $state/qemu.log" >&2; return 1
}

boot() {  # boot DISK VARS [extra qemu args...]
    local disk=$1 vars=$2; shift 2
    local Q; Q=$(qemu)
    [ -f "$vars" ] || install -m600 "$Q/share/qemu/edk2-i386-vars.fd" "$vars"
    running && { echo "the build VM is already running" >&2; exit 1; }
    setsid "$Q/bin/qemu-system-x86_64" \
        -name sh1m3ji-build -machine q35,accel=kvm -cpu host -smp 4 -m 8192 \
        -drive if=pflash,format=raw,readonly=on,file="$Q/share/qemu/edk2-x86_64-code.fd" \
        -drive if=pflash,format=raw,file="$vars" \
        -device ahci,id=ahci \
        -drive id=disk,if=none,file="$disk",format=qcow2,discard=unmap -device ide-hd,drive=disk,bus=ahci.0,bootindex=1 \
        -netdev user,id=net0,hostfwd=tcp:127.0.0.1:2222-:22 -device e1000e,netdev=net0 \
        -device qemu-xhci -device usb-tablet -display none -vnc 127.0.0.1:7 \
        -qmp unix:qmp.sock,server=on,wait=off -pidfile qemu.pid "$@" > qemu.log 2>&1 < /dev/null &
    for _ in $(seq 1 20); do running && return 0; sleep 0.5; done
    echo "QEMU did not start; see $state/qemu.log" >&2; exit 1
}

shutdown_vm() {
    running || return 0
    python3 -I "$here/qmp.py" "$state/qmp.sock" powerdown >/dev/null || true
    for _ in $(seq 1 60); do running || return 0; timeout 5 tail -f /dev/null || true; done
    python3 -I "$here/qmp.py" "$state/qmp.sock" quit >/dev/null || true
}

case "${1:-}" in
install)
    iso=$(realpath "$(abs "${2:?usage: build-vm.sh install WINDOWS.iso}")")
    [ -e base.qcow2 ] && { echo "base.qcow2 exists; delete it first to reinstall" >&2; exit 1; }
    [ -f id_vm ] || ssh-keygen -q -t ed25519 -N "" -C "sh1m3ji-build-vm" -f id_vm
    rm -rf answer && mkdir answer
    cp "$here/autounattend.xml" "$here/vm-setup.ps1" answer/ && cp id_vm.pub answer/vm_key.pub
    Q=$(qemu)
    nix shell --inputs-from "$repo" nixpkgs#xorriso -c xorriso -as mkisofs -quiet -J -r -V ANSWER -o answer.iso answer 2>/dev/null
    "$Q/bin/qemu-img" create -q -f qcow2 base.qcow2 80G
    rm -f vars.fd known_hosts
    boot base.qcow2 vars.fd \
        -drive id=win,if=none,media=cdrom,readonly=on,file="$iso" -device ide-cd,drive=win,bus=ahci.1,bootindex=0 \
        -drive id=ans,if=none,media=cdrom,readonly=on,file=answer.iso -device ide-cd,drive=ans,bus=ahci.2
    # "Press any key to boot from CD": keep pressing for the first 25 seconds.
    python3 -I "$here/qmp.py" qmp.sock key-spam 25 >/dev/null 2>&1 || true
    echo "Windows Setup is running (VNC 127.0.0.1:5907). Waiting for SSH..."
    wait_ssh 360
    vm_ps 'while (-not (Test-Path C:\vm-setup.done)) { Start-Sleep 10 }; "setup done"'
    exec "$0" provision
    ;;
provision)  # second half of install; can be re-run while the new base VM is up
    running || { echo "the base VM is not running" >&2; exit 1; }
    vm_ps 'New-Item -ItemType Directory -Force C:\adk | Out-Null'
    vm_scp "$inputs"/adksetup-*.exe Rin@127.0.0.1:C:/adk/adksetup.exe
    vm_scp "$inputs"/adkwinpesetup-*.exe Rin@127.0.0.1:C:/adk/adkwinpesetup.exe
    vm_ps '$ProgressPreference = "SilentlyContinue"
$a = Start-Process C:\adk\adksetup.exe -ArgumentList "/quiet /norestart /ceip off /features OptionId.DeploymentTools" -Wait -PassThru
$b = Start-Process C:\adk\adkwinpesetup.exe -ArgumentList "/quiet /norestart /ceip off /features OptionId.WindowsPreinstallationEnvironment" -Wait -PassThru
"ADK exit $($a.ExitCode), WinPE add-on exit $($b.ExitCode)"
Remove-Item C:\adk -Recurse -Force
$kits = "${env:ProgramFiles(x86)}\Windows Kits\10\Assessment and Deployment Kit"
"oscdimg: " + (Test-Path "$kits\Deployment Tools\amd64\Oscdimg\oscdimg.exe")
"winpe: " + (Test-Path "$kits\Windows Preinstallation Environment\amd64\en-us\winpe.wim")
# Smaller base copy: drop update leftovers, then TRIM so the freed space leaves the qcow2.
Dism.exe /Online /Cleanup-Image /StartComponentCleanup /ResetBase /Quiet | Out-Null
Optimize-Volume -DriveLetter C -ReTrim -ErrorAction SilentlyContinue'
    shutdown_vm
    chmod 444 base.qcow2
    echo "Base ready: $state/base.qcow2. Save it with: build-vm.sh save-base /run/media/\$USER/UwU/sh1m3ji-build-vm"
    ;;
save-base)
    dest=$(abs "${2:?usage: build-vm.sh save-base DIR}")
    running && { echo "stop the VM first" >&2; exit 1; }
    mkdir -p "$dest"
    Q=$(qemu)
    "$Q/bin/qemu-img" convert -p -c -O qcow2 base.qcow2 "$dest/base.qcow2.partial"
    mv "$dest/base.qcow2.partial" "$dest/base.qcow2"
    install -m600 vars.fd id_vm "$dest/" && install -m644 id_vm.pub "$dest/"
    (cd "$dest" && sha256sum base.qcow2 > base.qcow2.sha256) && sync
    ls -la "$dest"
    ;;
restore-base)
    src=$(abs "${2:?usage: build-vm.sh restore-base DIR}")
    [ -e base.qcow2 ] && { echo "base.qcow2 already exists here" >&2; exit 1; }
    (cd "$src" && sha256sum -c base.qcow2.sha256)
    cp "$src/base.qcow2" base.qcow2.partial && mv base.qcow2.partial base.qcow2 && chmod 444 base.qcow2
    install -m600 "$src/vars.fd" "$src/id_vm" . && install -m644 "$src/id_vm.pub" .
    echo "restored $state/base.qcow2"
    ;;
start)
    [ -f base.qcow2 ] || { echo "no base image: run install or restore-base first" >&2; exit 1; }
    Q=$(qemu)
    rm -f work.qcow2 scratch.qcow2
    "$Q/bin/qemu-img" create -q -f qcow2 -F qcow2 -b "$state/base.qcow2" work.qcow2
    "$Q/bin/qemu-img" create -q -f qcow2 scratch.qcow2 150G
    install -m600 vars.fd work-vars.fd
    boot work.qcow2 work-vars.fd -drive id=scratch,if=none,file=scratch.qcow2,format=qcow2,discard=unmap \
        -device ide-hd,drive=scratch,bus=ahci.3
    wait_ssh 60
    vm_ps '$ProgressPreference = "SilentlyContinue"
$disk = Get-Disk | Where-Object PartitionStyle -eq RAW | Select-Object -First 1
Initialize-Disk -Number $disk.Number -PartitionStyle GPT
$p = New-Partition -DiskNumber $disk.Number -UseMaximumSize -DriveLetter B
Format-Volume -Partition $p -FileSystem NTFS -NewFileSystemLabel Build -Confirm:$false | Out-Null
"B: ready, $([int]((Get-Volume -DriveLetter B).SizeRemaining / 1GB)) GB free"'
    ;;
stop)
    shutdown_vm
    rm -f work.qcow2 scratch.qcow2 work-vars.fd
    echo "stopped"
    ;;
ssh) shift; vm_ssh "$@" ;;
ps) vm_ps "${2:?usage: build-vm.sh ps SCRIPT}" ;;
scp) shift; vm_scp "$@" ;;
iso)
    version=${2:?usage: build-vm.sh iso VERSION DEST}; dest=$(abs "${3:?usage: build-vm.sh iso VERSION DEST}")
    name="sh1m3ji-$version"
    running || { echo "start the VM first" >&2; exit 1; }
    iso=$(ls "$inputs"/windows11-*.iso | head -1)
    tar=$(mktemp --suffix=.tar)
    (cd "$repo" && git ls-files -z | tar --null -T - -cf "$tar")
    vm_ps 'New-Item -ItemType Directory -Force B:\build\repo, B:\build\inputs, B:\build\apps, B:\build\private, B:\build\out, B:\tmp | Out-Null; "dirs"'
    vm_scp "$tar" Rin@127.0.0.1:B:/build/repo.tar && rm -f "$tar"
    vm_scp "$iso" Rin@127.0.0.1:B:/build/inputs/windows.iso
    vm_scp "$inputs/rin-fonts.zip" "$inputs/winutil-26.11.13.ps1" "$inputs/OOSU10-3.7.1143.exe" Rin@127.0.0.1:B:/build/inputs/
    vm_scp -r "$repo"/artifacts/windows/apps/* Rin@127.0.0.1:B:/build/apps/
    vm_scp "$repo"/migration-private/windows-nvme-serial.txt "$repo"/migration-private/windows-nvme-namespace.json \
        "$repo"/migration-private/windows-profile.jpg Rin@127.0.0.1:B:/build/private/
    sha=$(cut -c1-64 "$repo/artifacts/windows/sh1m3ji.source.sha256")
    vm_ps "\$ProgressPreference = 'SilentlyContinue'
\$env:TEMP = 'B:\\tmp'; \$env:TMP = 'B:\\tmp'
Set-Location B:\\build\\repo; tar.exe -xf ..\\repo.tar
\$t = Get-Date
& .\\windows\\sh1m3ji\\Build-Iso.ps1 -SourceIso B:\\build\\inputs\\windows.iso -SourceSha256 $sha \`
    -DiskSerialFile B:\\build\\private\\windows-nvme-serial.txt -DiskNamespaceFile B:\\build\\private\\windows-nvme-namespace.json \`
    -ProfilePicture B:\\build\\private\\windows-profile.jpg -FontsSource B:\\build\\inputs\\rin-fonts.zip \`
    -WinUtilScript B:\\build\\inputs\\winutil-26.11.13.ps1 -OoShutUpExe B:\\build\\inputs\\OOSU10-3.7.1143.exe \`
    -AppCache B:\\build\\apps -OutputIso B:\\build\\out\\$name.iso
\"BUILD DONE in \$([int]((Get-Date) - \$t).TotalMinutes) min\"" > "$state/$name.log"
    sed 's/<[^>]*>/ /g' "$state/$name.log" | grep -a -o -E 'BUILD DONE in [0-9]+ min|ISO written to [^ ]+|[A-Za-z.]*(Exception|Error)[^.]*' | sort -u
    grep -q 'BUILD DONE' "$state/$name.log" || { echo "build failed; log: $state/$name.log" >&2; exit 1; }
    (umask 077 && vm_scp "Rin@127.0.0.1:B:/build/out/$name.password.txt" "$repo/artifacts/windows/$name.password.txt")
    vm_scp "Rin@127.0.0.1:B:/build/out/$name.iso" "$dest/$name.iso.partial"
    (cd "$dest" && sha256sum "$name.iso.partial" | sed "s/\.partial\$//" > "$repo/artifacts/windows/$name.iso.sha256")
    mv "$dest/$name.iso.partial" "$dest/$name.iso" && sync
    cat "$repo/artifacts/windows/$name.iso.sha256"
    ;;
*) sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
