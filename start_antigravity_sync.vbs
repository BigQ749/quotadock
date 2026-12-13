Set sh = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
mon = dir & "\adapters\antigravity\monitor.py"
pyw = sh.ExpandEnvironmentStrings("%LOCALAPPDATA%\Programs\Python\Python314\pythonw.exe")
If Not fso.FileExists(pyw) Then
  pyw = sh.ExpandEnvironmentStrings("%LOCALAPPDATA%\Programs\Python\Python313\pythonw.exe")
End If
If Not fso.FileExists(pyw) Then
  pyw = sh.ExpandEnvironmentStrings("%LOCALAPPDATA%\Programs\Python\Python312\pythonw.exe")
End If
If Not fso.FileExists(pyw) Then
  pyw = "pythonw.exe"
End If
sh.Run """" & pyw & """ """ & mon & """ --sync-only", 0, False
