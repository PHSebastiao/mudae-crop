; Instalador Windows do Mudae Crop (issue #68, spec §3 S5).
;
; Por usuário, sem pedir administrador: instala em
; %LOCALAPPDATA%\Programs\Mudae Crop, com atalhos e desinstalador
; registrados em HKCU. Os defines vêm do package-windows.ps1:
;   /DSTAGE_DIR=<pasta preparada> /DOUTFILE=<setup.exe>
;   /DVERSION=0.1.0 /DVARIANT=basic|full
; A página de licença mostra os avisos do pacote (THIRD-PARTY-NOTICES).

Unicode true
SetCompressor /SOLID lzma

!ifndef STAGE_DIR
  !error "STAGE_DIR define required"
!endif
!ifndef OUTFILE
  !error "OUTFILE define required"
!endif
!ifndef VERSION
  !define VERSION "0.1.0"
!endif

!define PRODUCT_NAME "Mudae Crop"
; O app original (até a 0.4.1) cria "mudae crop.lnk" na área de trabalho, e o
; Windows não diferencia maiúsculas. Se a pessoa quiser manter os dois, o
; atalho novo usa o outro nome para não apagar o dela.
!define SHORTCUT_NAME "Mudae Crop"
!define SHORTCUT_BESIDE_OLD "Mudae Crop (novo)"
; Nome que as versões de teste (0.5.x) usavam.
!define SHORTCUT_BETA "Mudae Crop (teste)"
!define OLD_UNINSTALL_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\mudae crop"
!define PRODUCT_PUBLISHER "Mudae Crop"
!define UNINSTALL_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\MudaeCrop"

Name "${PRODUCT_NAME} ${VERSION}"
OutFile "${OUTFILE}"
InstallDir "$LOCALAPPDATA\Programs\Mudae Crop"
InstallDirRegKey HKCU "Software\Mudae Crop" "InstallDir"
RequestExecutionLevel user
ShowInstDetails show
ShowUninstDetails show

VIProductVersion "${VERSION}.0"
VIAddVersionKey "ProductName" "${PRODUCT_NAME}"
VIAddVersionKey "ProductVersion" "${VERSION}"
VIAddVersionKey "FileDescription" "${PRODUCT_NAME} installer"
VIAddVersionKey "FileVersion" "${VERSION}"

!include "MUI2.nsh"
!include "LogicLib.nsh"
!include "FileFunc.nsh"

!define MUI_ICON "..\packages\mudae_crop\mudae-crop.ico"
!define MUI_UNICON "..\packages\mudae_crop\mudae-crop.ico"
!define MUI_ABORTWARNING
!define MUI_FINISHPAGE_RUN "$INSTDIR\mudae_crop.exe"
!define MUI_FINISHPAGE_RUN_TEXT "Abrir o Mudae Crop"
!define MUI_FINISHPAGE_TITLE "Instalação concluída"
!define MUI_FINISHPAGE_TEXT "O Mudae Crop foi instalado. Os avisos de licença dos componentes estão na pasta licenses em $INSTDIR$\r$\n$\r$\nNada é instalado automaticamente pelo aplicativo depois: uma versão nova é apenas avisada e abre a página da release (Configurações)."

!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_LICENSE "${STAGE_DIR}\licenses\THIRD-PARTY-NOTICES.txt"
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH

!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES

!insertmacro MUI_LANGUAGE "PortugueseBR"
!insertmacro MUI_LANGUAGE "English"

LangString RemoveOld ${LANG_PORTUGUESEBR} "A versão anterior do Mudae Crop está instalada. Remover?$\r$\n$\r$\nSuas configurações e o histórico são mantidos e passam para a versão nova. Se ela estiver aberta, será fechada."
LangString RemoveOld ${LANG_ENGLISH} "The previous version of Mudae Crop is installed. Remove it?$\r$\n$\r$\nYour settings and history are kept and carried over to the new version. If it is open, it will be closed."

Var OldDir
Var DesktopName

; Desinstala o app original pelo desinstalador dele. Em silêncio ele não apaga
; settings.json nem history.json, que o app novo importa ao abrir. Com _?= ele
; roda no lugar (dá para esperar) e não apaga a si mesmo: sobra para cá.
Function RemoveOldApp
  ReadRegStr $OldDir HKCU "${OLD_UNINSTALL_KEY}" "UninstallString"
  ${If} $OldDir == ""
    Return
  ${EndIf}
  StrCpy $0 $OldDir 1
  ${If} $0 == '"'
    StrCpy $OldDir $OldDir -1 1
  ${EndIf}
  ${GetParent} $OldDir $OldDir
  ${If} $OldDir == ""
  ${OrIf} $OldDir == $INSTDIR
  ${OrIfNot} ${FileExists} "$OldDir\uninstall.exe"
    Return
  ${EndIf}
  MessageBox MB_YESNO|MB_ICONQUESTION "$(RemoveOld)" /SD IDYES IDYES remove
  Return
  remove:
  ExecWait '"$OldDir\uninstall.exe" /S _?=$OldDir'
  ${IfNot} ${FileExists} "$OldDir\mudae-crop.exe"
    Delete "$OldDir\uninstall.exe"
    RMDir "$OldDir"
  ${EndIf}
FunctionEnd

Section "Mudae Crop"
  SetOutPath "$INSTDIR"
  ; A pasta preparada já traz executável, auxiliares (waifu2x sempre;
  ; ffmpeg só na variante full), licenses/, README.txt e BUILD-INFO.json
  ; no layout que o aplicativo procura na própria pasta.
  File /r "${STAGE_DIR}\*.*"

  Delete "$DESKTOP\${SHORTCUT_BETA}.lnk"
  Delete "$SMPROGRAMS\Mudae Crop\${SHORTCUT_BETA}.lnk"
  Call RemoveOldApp
  StrCpy $DesktopName "${SHORTCUT_NAME}"
  ReadRegStr $0 HKCU "${OLD_UNINSTALL_KEY}" "UninstallString"
  ${If} $0 != ""
    StrCpy $DesktopName "${SHORTCUT_BESIDE_OLD}"
  ${Else}
    Delete "$DESKTOP\${SHORTCUT_BESIDE_OLD}.lnk"
  ${EndIf}

  CreateDirectory "$SMPROGRAMS\Mudae Crop"
  ; O modelo padrão do waifu2x (models-cunet) é relativo à pasta de
  ; trabalho; atalho sem StartIn herda a pasta do destino no Windows.
  CreateShortCut "$SMPROGRAMS\Mudae Crop\${SHORTCUT_NAME}.lnk" "$INSTDIR\mudae_crop.exe" "" "$INSTDIR\mudae-crop.ico" 0 SW_SHOWNORMAL "" "Mudae Crop"
  CreateShortCut "$DESKTOP\$DesktopName.lnk" "$INSTDIR\mudae_crop.exe" "" "$INSTDIR\mudae-crop.ico" 0 SW_SHOWNORMAL "" "Mudae Crop"

  WriteUninstaller "$INSTDIR\uninstall.exe"
  WriteRegStr HKCU "Software\Mudae Crop" "InstallDir" "$INSTDIR"
  WriteRegStr HKCU "Software\Mudae Crop" "DesktopShortcut" "$DesktopName"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayName" "${SHORTCUT_NAME}"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayIcon" "$INSTDIR\mudae-crop.ico"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "Publisher" "${PRODUCT_PUBLISHER}"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "UninstallString" '"$INSTDIR\uninstall.exe"'
  WriteRegStr HKCU "${UNINSTALL_KEY}" "QuietUninstallString" '"$INSTDIR\uninstall.exe" /S'
  WriteRegDWORD HKCU "${UNINSTALL_KEY}" "NoModify" 1
  WriteRegDWORD HKCU "${UNINSTALL_KEY}" "NoRepair" 1
SectionEnd

Section "Uninstall"
  ReadRegStr $0 HKCU "Software\Mudae Crop" "DesktopShortcut"
  ${If} $0 != ""
    Delete "$DESKTOP\$0.lnk"
  ${EndIf}
  Delete "$SMPROGRAMS\Mudae Crop\${SHORTCUT_NAME}.lnk"
  RMDir "$SMPROGRAMS\Mudae Crop"
  RMDir /r "$INSTDIR"
  DeleteRegKey HKCU "${UNINSTALL_KEY}"
  DeleteRegKey HKCU "Software\Mudae Crop"
SectionEnd
