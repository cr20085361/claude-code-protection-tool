# Read Win32 resources as data. Never run a candidate EXE to decide whether to install it.
[CmdletBinding()]
param([string]$LauncherAssembly=(Join-Path $PSScriptRoot 'runtime\ClaudeProGuard.exe'))
$ErrorActionPreference='Stop'
$source=Join-Path $PSScriptRoot 'ClaudeGuard.ico'
$hash='BE37616997C75515CF43E2AC7A8805B05D4EC117BCB1F9341E253D2A492B5EAC'
$bytes=[IO.File]::ReadAllBytes($source)
if([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) -ne $hash){throw 'ClaudeGuard.ico integrity check failed.'}
if(-not ('ClaudeGuardIconResources' -as [type])){
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
public static class ClaudeGuardIconResources {
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode)] static extern IntPtr LoadLibraryEx(string path,IntPtr file,uint flags);
    [DllImport("kernel32.dll")] static extern bool FreeLibrary(IntPtr module);
    [DllImport("kernel32.dll")] static extern IntPtr FindResource(IntPtr module,IntPtr name,IntPtr type);
    [DllImport("kernel32.dll")] static extern uint SizeofResource(IntPtr module,IntPtr resource);
    [DllImport("kernel32.dll")] static extern IntPtr LoadResource(IntPtr module,IntPtr resource);
    [DllImport("kernel32.dll")] static extern IntPtr LockResource(IntPtr resource);
    static byte[] Read(IntPtr module,int type,int id,int expected) {
        IntPtr res=FindResource(module,(IntPtr)id,(IntPtr)type);
        if(res==IntPtr.Zero || SizeofResource(module,res)!=expected)
            throw new InvalidDataException("Missing or invalid icon resource. Rebuild with Build-ClaudeShortcut.ps1.");
        IntPtr data=LockResource(LoadResource(module,res));
        if(data==IntPtr.Zero)throw new InvalidDataException("Cannot read icon resource.");
        byte[] bytes=new byte[expected];
        Marshal.Copy(data,bytes,0,expected);
        return bytes;
    }
    public static int[] Check(string path,byte[] ico) {
        IntPtr module=LoadLibraryEx(path,IntPtr.Zero,0x22); // data file + image resource
        if(module==IntPtr.Zero)throw new IOException("Cannot open launcher resources.");
        try {
            int count=BitConverter.ToUInt16(ico,4);
            byte[] group=Read(module,14,32512,6+14*count);
            for(int j=0;j<6;j++)if(group[j]!=ico[j])throw new InvalidDataException("Icon group mismatch.");
            int[] sizes=new int[count];
            for(int i=0;i<count;i++) {
                int src=6+i*16, dst=6+i*14;
                for(int j=0;j<12;j++)if(ico[src+j]!=group[dst+j])throw new InvalidDataException("Icon directory mismatch.");
                int offset=BitConverter.ToInt32(ico,src+12);
                byte[] image=Read(module,3,BitConverter.ToUInt16(group,dst+12),BitConverter.ToInt32(ico,src+8));
                for(int j=0;j<image.Length;j++)if(image[j]!=ico[offset+j])throw new InvalidDataException("Icon frame mismatch.");
                sizes[i]=ico[src]==0?256:ico[src];
            }
            return sizes;
        }finally{FreeLibrary(module);}
    }
}
'@
}
$full=(Resolve-Path -LiteralPath $LauncherAssembly).Path
$frames=[ClaudeGuardIconResources]::Check($full,$bytes)
[pscustomobject]@{Passed=$true;IconHash=$hash;Sizes=$frames;LauncherPath=$full}
