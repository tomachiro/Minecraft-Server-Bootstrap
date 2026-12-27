Instalador y gestor todo-en-uno en Bash para desplegar, configurar y mantener servidores de Minecraft (Java Edition) en VMs Linux (como Google Cloud) o equipos locales con Debian/Ubuntu.

## Requisitos y sistemas compatibles
- **Sistemas operativos:** Ubuntu Server / Debian (probado en `x86_64` y `arm64`). En Windows requiere **WSL2** con Ubuntu o Debian.
- **Permisos:** usuario con acceso a `sudo` (para instalar paquetes y crear `/opt/minecraft`).
- **Importante:** ejecutar siempre con **`bash`** (`./setup.sh` o `bash setup.sh`), **no** con `sh setup.sh` (en Debian/Ubuntu `sh` apunta a `dash` y no soporta la sintaxis del script).

### Dependencias
El script verifica e instala automáticamente lo necesario vía `apt-get` si falta alguno:
- **Utilidades base:** `curl`, `wget`, `unzip`, `jq`, `screen`, `python3`, `ufw`, `apt-transport-https`, `gpg`, `ca-certificates`.
- **Java (Eclipse Temurin):** se detecta e instala automáticamente según la versión de Minecraft elegida:
  - `1.12` – `1.16.5` → **Java 8**
  - `1.17` – `1.20.4` → **Java 17**
  - `1.20.5+` → **Java 21** (o **25** si aplica en ramas superiores)

## Uso rápido

```bash
git clone [https://github.com/tomachiro/Minecraft-Server-Bootstrap.git](https://github.com/tomachiro/Minecraft-Server-Bootstrap.git)
cd Minecraft-Server-Bootstrap
chmod +x setup.sh
./setup.sh
```
---

### En qué sistemas funciona
- **Funciona directo:** **Ubuntu Server / Debian** (incluyendo VMs de Google Cloud/Oracle en `x86_64` y `arm64`),por el uso de `apt-get`, `systemd` y `screen`.
- **uso disintos:** **Windows nativo** (requiere **WSL2** con Ubuntu/Debian).

---
