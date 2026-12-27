# Minecraft-Server-Bootstrap# Minecraft Server Bootstrap (`setup.sh`)

Instalador modular en un solo script para desplegar y mantener servidores de Minecraft (Java Edition) en VMs Linux o equipos locales.

## Características
- **Selector paginado en vivo:** consulta Mojang, Fabric, Forge y NeoForge y muestra 5 versiones por página (`6` anterior, `7` siguiente) con formato `version--loader1--loader2`.
- **Java automático:** instala Eclipse Temurin acorde a la versión de Minecraft (8, 17, 21 o 25).
- **7 preguntas rápidas al instalar:** URL de `.zip` / *Server Pack*, MOTD (por defecto `server script tomachiro`), slots (por defecto `8`), `online-mode`, dificultad, RAM recomendada con detección automática y arranque inmediato.
- **Detección de instalación previa:** si ya existe el servidor, ofrece `1) Iniciar y ver la consola`, `2) Configurar`, `3) Reparar` (con respaldo y parada limpia) y `4) Reinstalar`.
- **Soporte `systemd` opcional:** `ENABLE_SYSTEMD=s ./setup.sh` habilita `minecraft.service`.

## Uso rápido
```bash
git clone [https://github.com/tomachiro/Minecraft-Server-Bootstrap.git](https://github.com/tomachiro/Minecraft-Server-Bootstrap.git)
cd TU_REPO
chmod +x setup.sh
./setup.sh

```
---

### En qué sistemas funciona
- **Funciona directo:** **Ubuntu Server / Debian** (incluyendo VMs de Google Cloud/Oracle en `x86_64` y `arm64`),por el uso de `apt-get`, `systemd` y `screen`.
- **uso disintos:** **Windows nativo** (requiere **WSL2** con Ubuntu/Debian).

---
