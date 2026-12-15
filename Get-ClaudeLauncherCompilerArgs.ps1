# Same .NET Framework references and source set for production and native fixtures.
$framework=Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319'
foreach($assembly in 'WindowsBase','UIAutomationClient','UIAutomationTypes'){
    '/reference:'+(Join-Path $framework "WPF\$assembly.dll")
}
'/reference:System.Runtime.dll'
'/reference:System.Runtime.WindowsRuntime.dll'
'/reference:System.Runtime.InteropServices.WindowsRuntime.dll'
foreach($part in 'Foundation','Globalization','Graphics','Media','Storage'){
    '/reference:'+(Join-Path $env:WINDIR "System32\WinMetadata\Windows.$part.winmd")
}
foreach($unit in 'ClaudeGuardLauncher','ClaudeUsage','ClaudeUsageReader','ClaudeUsageAutomation','ClaudeDashboard'){
    Join-Path $PSScriptRoot ($unit+'.cs')
}
