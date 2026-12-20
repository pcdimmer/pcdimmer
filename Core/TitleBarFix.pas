unit TitleBarFix;

// Windows wertet Mausklicks auf Titelleisten in eigenen Warteschleifen aus, welche
// keine Nachrichten verteilen. Timer, die über TThread.Synchronize arbeiten (z.B. der
// AutoFader), stehen währenddessen still:
//   - Titelleiste: ca. 500ms, bis Windows zwischen Klick und Ziehen entschieden hat
//   - Minimieren/Maximieren/Schließen/Hilfe sowie Rechtsklick auf die Titelleiste:
//     solange die Maustaste gedrückt ist

interface

procedure InstallTitleBarFix; // einmalig nach Application.Initialize aufrufen

implementation

uses
  Windows, Messages, Classes, Forms;

const
  WM_SYNCHRONIZENOW = WM_USER + 1;

type
  TTitleBarFix = class
  private
    FWnd: HWND;
    FOriginalWake: TNotifyEvent;
    procedure WakeMainThread(Sender: TObject);
    procedure WndProc(var Msg: TMessage);
  end;

var
  Fix: TTitleBarFix = nil;
  Hook: HHOOK = 0;
  MouseLoopActive: boolean = false;

// Wird von den Timer-Threads aufgerufen, wenn der UI-Thread Synchronize-Aufrufe abarbeiten soll
procedure TTitleBarFix.WakeMainThread(Sender: TObject);
begin
  FOriginalWake(Sender);

  if MouseLoopActive then
  begin
    // Gesendete Nachrichten stellt Windows im Gegensatz zu geposteten auch in seinen Warteschleifen zu
    if (GetAsyncKeyState(VK_LBUTTON) < 0) or (GetAsyncKeyState(VK_RBUTTON) < 0) then
      SendNotifyMessage(FWnd, WM_SYNCHRONIZENOW, 0, 0)
    else
      MouseLoopActive := false;
  end;
end;

procedure TTitleBarFix.WndProc(var Msg: TMessage);
begin
  if Msg.Msg = WM_SYNCHRONIZENOW then
  begin
    try
      CheckSynchronize;
    except
      Application.HandleException(Self);
    end;
  end else
    Msg.Result := DefWindowProc(FWnd, Msg.Msg, Msg.WParam, Msg.LParam);
end;

// Ab jetzt Synchronize-Aufrufe direkt zustellen, bis die Maustaste losgelassen wird
procedure BeginMouseLoop;
begin
  MouseLoopActive := true;
  // Ein bereits gemeldeter Aufruf käme sonst erst nach der Warteschleife an und hielte seinen Timer-Thread solange fest
  SendNotifyMessage(Fix.FWnd, WM_SYNCHRONIZENOW, 0, 0);
end;

// Hook statt Application.OnMessage, damit auch die Fenster der Plugins erfasst werden
function GetMessageHook(Code: integer; wParam: WPARAM; lParam: LPARAM): LRESULT; stdcall;
begin
  if (Code = HC_ACTION) and (wParam = PM_REMOVE) then
  begin
    case PMsg(lParam)^.message of
      WM_NCLBUTTONDOWN:
        case PMsg(lParam)^.wParam of
          HTCAPTION:
            // Eine Mausbewegung beendet die Wartezeit sofort
            PostMessage(PMsg(lParam)^.hwnd, WM_MOUSEMOVE, 0, 0);
          HTMINBUTTON, HTMAXBUTTON, HTCLOSE, HTHELP:
            BeginMouseLoop;
        end;
      WM_NCRBUTTONDOWN:
        BeginMouseLoop;
    end;
  end;
  Result := CallNextHookEx(Hook, Code, wParam, lParam);
end;

procedure InstallTitleBarFix;
begin
  if Assigned(Fix) or not Assigned(Classes.WakeMainThread) then exit;

  Fix := TTitleBarFix.Create;
  Fix.FWnd := AllocateHWnd(Fix.WndProc);
  Fix.FOriginalWake := Classes.WakeMainThread;
  Classes.WakeMainThread := Fix.WakeMainThread;
  Hook := SetWindowsHookEx(WH_GETMESSAGE, @GetMessageHook, 0, GetCurrentThreadId);
end;

initialization

finalization
  if Hook <> 0 then
    UnhookWindowsHookEx(Hook);
  // Fix bleibt bis zum Prozessende bestehen, da noch Timer-Threads laufen können
end.
