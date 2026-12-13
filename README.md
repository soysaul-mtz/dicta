# Dicta

Dictado por voz para Mac. Mantienes **⌥ Espacio**, hablas, sueltas, y el texto se pega donde estés escribiendo, ya con puntuación y con tus nombres bien escritos.

Es un reemplazo propio de Superwhisper: la voz se transcribe dentro de la Mac (no sale a internet) y Claude corrige el texto con tu vocabulario.

## Qué necesita la computadora

- Mac con macOS 14 o más nuevo. Con chip Apple (M1 en adelante) transcribe en 1 a 3 segundos; en Intel funciona pero lento.
- [Homebrew](https://brew.sh).
- Las herramientas de Apple para compilar (`xcode-select --install`).
- Claude Code instalado y con sesión iniciada (comando `claude`). Sin él, Dicta pega el texto tal como lo oye.
- Unos 700 MB libres.

## Instalar

La carpeta tiene que quedar en `~/Proyectos/dictado`: la app busca ahí su vocabulario y su modelo.

```
mkdir -p ~/Proyectos
git clone https://github.com/soysaul-mtz/dicta.git ~/Proyectos/dictado
cd ~/Proyectos/dictado
./instalar.sh
```

El instalador baja el modelo de voz (574 MB), compila la app y la abre. Al final te pide dos permisos que solo tú puedes dar: **Micrófono** y **Accesibilidad**.

## Usar

| Acción | Cómo |
|---|---|
| Dictar | Mantén ⌥ Espacio, habla y suelta |
| Cancelar | Esc |
| Opciones | Ícono de Dicta en la barra de arriba |

## Lo que puedes cambiar

Son archivos de texto. Se leen en cada dictado, no hay que recompilar.

| Archivo | Para qué |
|---|---|
| `vocabulario.txt` | Tus nombres y términos. Formato: `Término correcto \| cómo lo oye mal`. Con `!` al inicio la variante se reemplaza siempre. |
| `instrucciones.md` | Las reglas con las que Claude corrige el texto. |
| `config.json` | Atajo, modelo de Claude (`sonnet` o `haiku`), si pule con Claude, si pausa la música al dictar. |

El vocabulario y las instrucciones que vienen son los de Saúl. En otra computadora conviene cambiarlos por los de quien la usa.

## Privacidad

Dicta no guarda audios ni textos. El audio vive unos segundos en una carpeta temporal y se borra al transcribir. `dicta.log` solo anota tiempos y cuántas palabras hubo.

## Si algo falla

- **No pega el texto:** falta el permiso de Accesibilidad. Si ya estaba activado y dejó de funcionar tras recompilar, corre `tccutil reset Accessibility com.saul.dicta`, abre Dicta y actívalo otra vez.
- **Tarda mucho o no pule:** revisa que `claude` funcione en la terminal (`claude -p "hola"`).
- **«Falta whisper-server»:** `brew install whisper-cpp`.
- El registro está en `dicta.log`.

## Cambiar el código

Todo está en `Dicta.swift`. Después de editarlo: `./build.sh --abrir`.
