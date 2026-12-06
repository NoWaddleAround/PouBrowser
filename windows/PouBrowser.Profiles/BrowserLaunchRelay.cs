using System;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Linq;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.Win32.SafeHandles;

namespace PouBrowser;

internal static class BrowserLaunchRelay
{
    private static readonly TimeSpan ConnectionTimeout = TimeSpan.FromSeconds(5);
    private static readonly TimeSpan RequestTimeout = TimeSpan.FromSeconds(3);

    internal static string Name()
    {
        using var identity = WindowsIdentity.GetCurrent();
        using var process = Process.GetCurrentProcess();
        return $"NoWaddleAround.PouBrowser.Launch.v1.{identity.User?.Value}.{process.SessionId}";
    }

    internal static bool TryClaim(Mutex owner, int waitMilliseconds = 0)
    {
        try { return owner.WaitOne(waitMilliseconds); }
        catch (AbandonedMutexException) { return true; }
    }

    internal static async Task<bool> TryForwardAsync(string name, BrowserLaunchMessage message)
    {
        try
        {
            using var client = new NamedPipeClientStream(".", name, PipeDirection.InOut,
                PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly, TokenImpersonationLevel.Identification);
            using var connection = new CancellationTokenSource(ConnectionTimeout);
            await client.ConnectAsync(connection.Token).ConfigureAwait(false);
            if (GetNamedPipeServerProcessId(client.SafePipeHandle, out var processId))
                _ = AllowSetForegroundWindow(processId);
            using var request = new CancellationTokenSource(RequestTimeout);
            await message.WriteAsync(client, request.Token).ConfigureAwait(false);
            var response = new byte[1];
            await client.ReadExactlyAsync(response.AsMemory(), request.Token).ConfigureAwait(false);
            return response[0] != 0;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or OperationCanceledException or
            InvalidDataException or System.Text.EncoderFallbackException)
        {
            return false;
        }
    }

    internal static async Task ListenAsync(string name,
        Func<BrowserLaunchMessage, CancellationToken, Task<bool>> activate, CancellationToken shutdown)
    {
        using var identity = WindowsIdentity.GetCurrent();
        if (identity.Owner is not { } owner || identity.User is not { } user) return;
        var security = new PipeSecurity();
        security.SetOwner(owner);
        security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        security.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.NetworkSid, null),
            PipeAccessRights.FullControl, AccessControlType.Deny));
        var logon = identity.Groups?.OfType<SecurityIdentifier>()
            .FirstOrDefault(group => group.IsWellKnown(WellKnownSidType.LogonIdsSid));
        security.AddAccessRule(new PipeAccessRule(logon ?? user, PipeAccessRights.FullControl, AccessControlType.Allow));
        var failures = 0;
        try
        {
            while (!shutdown.IsCancellationRequested)
            {
                try
                {
                    using var server = NamedPipeServerStreamAcl.Create(name, PipeDirection.InOut, 1,
                        PipeTransmissionMode.Byte, PipeOptions.Asynchronous, 0, 0, security);
                    await server.WaitForConnectionAsync(shutdown).ConfigureAwait(false);
                    failures = 0;
                    using var request = CancellationTokenSource.CreateLinkedTokenSource(shutdown);
                    request.CancelAfter(RequestTimeout);
                    var message = await BrowserLaunchMessage.ReadAsync(server, request.Token).ConfigureAwait(false);
                    var accepted = message is { } launch && await activate(launch, request.Token).ConfigureAwait(false);
                    var response = new byte[] { accepted ? (byte)1 : (byte)0 };
                    await server.WriteAsync(response.AsMemory(), request.Token).ConfigureAwait(false);
                    // Disconnecting the server can discard unread response bytes. The client closes after reading.
                    await server.ReadAsync(response.AsMemory(), request.Token).ConfigureAwait(false);
                }
                catch (OperationCanceledException) when (!shutdown.IsCancellationRequested)
                {
                    // This client did not finish in time.
                }
                catch (Exception error) when (!shutdown.IsCancellationRequested &&
                    (error is IOException or UnauthorizedAccessException))
                {
                    // A broken pipe is replaced while this process still owns the instance mutex.
                    if (++failures >= 10)
                    {
                        Debug.WriteLine("PouBrowser could not listen for external links.");
                        return;
                    }
                    await Task.Delay(100, shutdown).ConfigureAwait(false);
                }
            }
        }
        catch (Exception error) when (shutdown.IsCancellationRequested &&
            (error is IOException or OperationCanceledException or ObjectDisposedException))
        {
            // The final window closed.
        }
    }

    [DllImport("kernel32.dll", ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetNamedPipeServerProcessId(SafePipeHandle pipe, out uint processId);

    [DllImport("user32.dll", ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool AllowSetForegroundWindow(uint processId);
}
