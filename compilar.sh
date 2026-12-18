#!/bin/bash

# Todo lo que sigue (build/, toolsmac/, `cmake ..`) es relativo a la raiz del repo: llamado
# desde otra carpeta, compilaba el arbol de esa carpeta.
cd "$(dirname "$0")" || exit 1

# El .app y el ejecutable se llaman "LGA Video Downloader" (convencion LGA: el nombre visible
# arranca con "LGA" para que todas las apps queden juntas en /Applications). El nombre de
# ARCHIVO de los artefactos es otro y va sin espacios, porque viaja por URL en los releases.
APP_NAME="LGA Video Downloader"
ARTIFACT_NAME="LGA_Video_Downloader"

show_help() {
    echo "Uso: $0 [--release] [--no-run] [--wait]"
    echo ""
    echo "Opciones:"
    echo "  --release  Compilar en Release, en el arbol build-release/ (lo usa deploy.sh)."
    echo "             Sin esto: Debug en build/. Son arboles SEPARADOS para que deployar no"
    echo "             invalide la cache de desarrollo."
    echo "  --no-run   Compilar sin lanzar la app"
    echo "  --wait     Dejar la app en foreground: la terminal queda retenida hasta"
    echo "             cerrarla y se ven su stdout/stderr y su exit code."
    echo "             Por defecto la app se lanza en background y el script termina."
}

NO_RUN=false
# CONVENCION LGA — dos arboles: build/ (Debug, desarrollo) y build-release/ (Release, lo que
# empaqueta deploy.sh). Con un arbol solo, cada deploy tiraba la cache de desarrollo.
BUILD_TYPE=Debug
BUILD_DIR=build
# CONVENCION LGA — por defecto la app se lanza en BACKGROUND y el script termina enseguida.
# Dejarla en foreground retiene la terminal hasta que alguien cierre la app a mano, lo que
# cuelga al que compila (y a cualquier agente) por tiempo indefinido.
# Con --wait se recupera el foreground, util para ver un crash o un exit code.
WAIT_FOR_APP=false
while [[ $# -gt 0 ]]; do
    case "$1" in
        --release) BUILD_TYPE=Release; BUILD_DIR=build-release; shift ;;
        --no-run) NO_RUN=true; shift ;;
        --wait) WAIT_FOR_APP=true; shift ;;
        --help|-h) show_help; exit 0 ;;
        # Una opcion desconocida corta ANTES de cerrar o compilar nada: un `--norun` mal
        # escrito no compila, no cierra la app abierta y no la vuelve a lanzar.
        *)
            echo "ERROR: opcion desconocida: $1"
            echo ""
            show_help
            exit 1
            ;;
    esac
done

echo "Compilando VideoDownloader en $BUILD_TYPE (arbol $BUILD_DIR/)..."

# Matar SOLO el ejecutable del bundle de este proyecto.
# IMPORTANTE: no usar `pkill -f VideoDownloader` (patrón demasiado genérico:
# matchea procesos de extensiones de VSCode con `--folder-uri` al
# workspace `LGA_VideoDownloader` y provoca que VSCode los relance varias
# veces al arrancar el script). Apuntar al path completo del ejecutable
# dentro del .app.
pkill -f "${APP_NAME}.app/Contents/MacOS/${APP_NAME}" 2>/dev/null && echo "   - VideoDownloader terminado" || echo "   - VideoDownloader no estaba en ejecución"
sleep 1

# Crear directorio de compilación si no existe
mkdir -p "$BUILD_DIR"
# Un Xcode nuevo borra el SDK versionado que quedo en la cache (MacOSX27.2.sdk): se reconfiguran el
# arbol y sus sub-builds con el MacOSX.sdk sin version antes de compilar. Pieza copiada de la Base
# (LGA_Base_QT_C_Py, docs/Doc_SDK_Mac_Xcode.md).
./tools/macos/lga_mac_sdk.sh "$PWD/$BUILD_DIR" || { echo "Error reparando el SDK de macOS en $BUILD_DIR"; exit 1; }
cd "$BUILD_DIR"

# Configurar el proyecto con Qt de Homebrew (compatible con macOS Tahoe)
# Usar solo arquitectura ARM64 ya que Qt de Homebrew solo soporta ARM64
export CMAKE_PREFIX_PATH="/opt/homebrew"
export Qt6_DIR="/opt/homebrew/lib/cmake/Qt6"
# El SDK SIN version (MacOSX.sdk): `xcrun --show-sdk-path` da la ruta versionada, que desaparece con
# el proximo Xcode.
SDK_PATH="$(../tools/macos/lga_mac_sdk.sh --print-sdk)"
if [ -d "$SDK_PATH" ]; then
    export SDKROOT="$SDK_PATH"
else
    echo "Advertencia: SDK de macOS (MacOSX.sdk) no encontrado."
fi

cmake .. -G "Unix Makefiles" \
    -DCMAKE_PREFIX_PATH="/opt/homebrew" \
    -DQt6_DIR="/opt/homebrew/lib/cmake/Qt6" \
    -DCMAKE_BUILD_TYPE="$BUILD_TYPE" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
    -DCMAKE_OSX_ARCHITECTURES="arm64" \
    -DCMAKE_OSX_SYSROOT="$SDK_PATH"

# Compilar el proyecto. Si falla, el script corta: antes seguia y lanzaba el binario viejo.
if ! cmake --build .; then
    echo "ERROR: fallo la compilacion."
    exit 1
fi

# Volver al directorio principal
cd ..

# Copiar dependencias de Qt al bundle usando macdeployqt
echo "Copiando dependencias de Qt al bundle..."
QT_PATH="/opt/homebrew"
if [ -d "$QT_PATH" ]; then
    export PATH="$QT_PATH/bin:$PATH"
    export DYLD_LIBRARY_PATH="$QT_PATH/lib:$DYLD_LIBRARY_PATH"
    # Nota: macdeployqt tiene problemas con Homebrew Qt, pero la app funciona sin él
    # "$QT_PATH/bin/macdeployqt" "build/${APP_NAME}.app" -libpath="$QT_PATH/lib"
    echo "Dependencias de Qt disponibles en el sistema (Homebrew)."
else
    echo "Advertencia: Qt no encontrado en $QT_PATH. La aplicación puede no ejecutarse correctamente."
fi

# Crear carpeta toolsmac en el bundle y copiar herramientas
echo ""
echo "Preparando carpeta toolsmac..."
if [ -d "toolsmac" ]; then
    echo "Copiando herramientas desde carpeta toolsmac del proyecto..."
    cp -r toolsmac "$BUILD_DIR/${APP_NAME}.app/Contents/MacOS/"
    echo "Herramientas copiadas exitosamente."
else
    echo "Carpeta toolsmac del proyecto no encontrada o vacía."
fi

# Refrescar el cache de iconos del bundle: tras cambiar el .icns, el Dock/Finder pueden
# seguir mostrando el icono viejo por cache (iconservices). touch + lsregister -f fuerzan
# a re-leer el icono. Si el cache de Tahoe sigue pegajoso, cerrar sesion y volver a entrar.
LSREG="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [ "$BUILD_TYPE" = "Debug" ] && [ -d "build/${APP_NAME}.app" ]; then
    touch "build/${APP_NAME}.app"
    [ -x "$LSREG" ] && "$LSREG" -f "build/${APP_NAME}.app" >/dev/null 2>&1 || true
fi

echo ""
echo "Compilación completada. Ejecutando VideoDownloader..."
echo ""

if [ "$NO_RUN" = "true" ]; then
    echo "Ejecucion omitida (--no-run)"
    exit 0
fi

# Ejecutar la aplicación desde el bundle.
# CONVENCION LGA — por defecto en BACKGROUND (ver comentario de WAIT_FOR_APP arriba).
export QT_QPA_PLATFORM_PLUGIN_PATH="/opt/homebrew/share/qt/plugins/platforms"
APP_BIN="./$BUILD_DIR/${APP_NAME}.app/Contents/MacOS/${APP_NAME}"
if [ "$WAIT_FOR_APP" = "true" ]; then
    "$APP_BIN"
else
    # `set -m` (control de trabajos) le da a la app su PROPIO grupo de procesos. Sin eso queda
    # en el grupo de la terminal que corrio el script, y una herramienta que al cerrarse mata
    # ese grupo entero se lleva la app (medido el 2026-11-09: kill al grupo del shell mata un
    # proceso lanzado con `&` + `disown`; con `set -m` sobrevive). stdin desde /dev/null para
    # que, fuera del grupo de primer plano, la app no frene con SIGTTIN si lee la terminal.
    set -m
    "$APP_BIN" </dev/null >/dev/null 2>&1 &
    disown
    echo "   PID $! (background)."
    echo "   Usa --wait si necesitas ver su salida o su exit code en la terminal."
fi
