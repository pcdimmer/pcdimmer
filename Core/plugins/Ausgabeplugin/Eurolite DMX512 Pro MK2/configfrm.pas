unit configfrm;

interface

uses
  Windows, Messages, SysUtils, Variants, Classes, Graphics, Controls, Forms,
  Dialogs, StdCtrls, ExtCtrls, Registry, jpeg, dmxsender;

type
  TCallback = procedure(address,startvalue,endvalue,fadetime:integer);stdcall;
  TCallbackEvent = procedure(address,endvalue:integer);stdcall;

  TConfig = class(TForm)
    Label1: TLabel;
    portchange: TComboBox;
    Label2: TLabel;
    ConfigOK: TButton;
    Abbrechen: TButton;
    Bevel1: TBevel;
    Label4: TLabel;
    Edit2: TEdit;
    Label7: TLabel;
    Label3: TLabel;
    statuslabel: TLabel;
    Image1: TImage;
    Shape2: TShape;
    Label6: TLabel;
    Label5: TLabel;
    sendalwayscheck: TCheckBox;
    procedure FormShow(Sender: TObject);
    procedure input_number(var pos:integer; var s:string);
    procedure Edit2KeyUp(Sender: TObject; var Key: Word;
      Shift: TShiftState);
    procedure ActivateCOMPort(portnumber: integer);
    procedure portchangeSelect(Sender: TObject);
    procedure Edit2Change(Sender: TObject);
    procedure sendalwayscheckMouseUp(Sender: TObject; Button: TMouseButton;
      Shift: TShiftState; X, Y: Integer);
  private
    { Private-Deklarationen }
    TimerInterval:Cardinal;
    DMXOutput:TDMXSender;
    NotifyWnd:HWND;
    DMXValues:TDMXValues;
    HasValues:boolean;
    CommitPending:boolean;
    procedure NotifyWndProc(var Msg:TMessage);
    procedure CommitValues;
    procedure StartSender;
  public
    { Public-Deklarationen }
    comportnumber:integer;
    RefreshDLLValues:TCallback;
    RefreshDLLEvent:TCallbackEvent;
    issending:boolean;
    shutdown:boolean;
    constructor Create(AOwner:TComponent); override;
    destructor Destroy; override;
    procedure Startup;
    procedure StopSender;
    procedure SetChannel(Channel:integer; Value:Byte);
  end;

var
  Config: TConfig;

implementation

uses
  SetupApi, Cfg, CfgMgr32;

{$R *.dfm}

const
  WM_COMMITVALUES = WM_USER+101;

// Delphi wrapper for CM_Get_Device_ID

function GetDeviceID(Inst: DEVINST): string;
var
  Buffer: PChar;
  Size: ULONG;
begin
  CM_Get_Device_ID_Size(Size, Inst, 0);
  // Required! See DDK help for CM_Get_Device_ID
  Inc(Size);
  Buffer := AllocMem(Size * SizeOf(Char));
  CM_Get_Device_ID(Inst, Buffer, Size, 0);
  Result := Buffer;
  FreeMem(Buffer);
end;

// Delphi wrapper for SetupDiGetDeviceRegistryProperty

function GetRegistryPropertyString(PnPHandle: HDEVINFO; const DevData: TSPDevInfoData; Prop: DWORD): string;
var
  BytesReturned: DWORD;
  RegDataType: DWORD;
  Buffer: array [0..1023] of Char;
begin
  BytesReturned := 0;
  RegDataType := 0;
  Buffer[0] := #0;
  SetupDiGetDeviceRegistryProperty(PnPHandle, DevData, Prop,
    RegDataType, PByte(@Buffer[0]), SizeOf(Buffer), BytesReturned);
  Result := Buffer;
end;

function ExtractBus(DeviceID: string): string;
begin
  Result := Copy(DeviceID, 1, Pos('\', DeviceID) - 1);
end;

function GetModulePath : String;
var
  QueryRes: TMemoryBasicInformation;
  LBuffer: String;
begin
  VirtualQuery(@GetModulePath, QueryRes, SizeOf(QueryRes));
  SetLength(LBuffer, MAX_PATH);
  SetLength(LBuffer, GetModuleFileName(Cardinal(QueryRes.AllocationBase),
  PChar(LBuffer), Length(LBuffer)));
  result:=LBuffer;
end;

procedure TConfig.FormShow(Sender: TObject);
begin
//	FormCreate(Sender);
  Edit2.Text:=inttostr(TimerInterval);
  edit2.Color:=clWindow;
end;

constructor TConfig.Create(AOwner:TComponent);
begin
  inherited Create(AOwner);
  TimerInterval:=DMX_MININTERVAL;
  // eigenes Fenster, da das Handle des Formulars von der VCL neu erzeugt werden kann
  NotifyWnd:=Classes.AllocateHWnd(NotifyWndProc);
end;

destructor TConfig.Destroy;
begin
  // Der Sende-Thread wird in DLLDestroy beendet. Hier darf nicht auf ihn gewartet werden, da dieser
  // Destruktor auch beim Entladen der DLL (unter dem Loader-Lock von Windows) aufgerufen wird.
  Classes.DeallocateHWnd(NotifyWnd);
  inherited Destroy;
end;

procedure TConfig.StartSender;
begin
  StopSender;

  // Solange der Thread läuft, darf die DLL nicht aus dem Speicher entfernt werden
  LoadLibrary(PChar(GetModulePath));
  DMXOutput:=TDMXSender.Create('\\.\COM'+inttostr(comportnumber), TimerInterval, sendalwayscheck.Checked, NotifyWnd);
  if HasValues then
    DMXOutput.SetValues(DMXValues);
end;

procedure TConfig.StopSender;
begin
  if DMXOutput=nil then exit;
  FreeAndNil(DMXOutput);
  FreeLibrary(HInstance); // Gegenstück zu LoadLibrary in StartSender
end;

// Wird von PC_DIMMER für jeden geänderten Kanal einzeln aufgerufen und muss daher schnell sein
procedure TConfig.SetChannel(Channel:integer; Value:Byte);
begin
  if shutdown or (Channel<1) or (Channel>DMX_CHANNELS) then exit;
  if HasValues and (DMXValues[Channel]=Value) then exit;

  DMXValues[Channel]:=Value;
  HasValues:=true;

  // PC_DIMMER gibt zusammengehörige Änderungen (z.B. RGB oder Pan/Tilt) direkt nacheinander aus. Die Nachricht
  // wird erst danach verarbeitet, so dass alle Änderungen gemeinsam in einem DMX-Frame landen.
  if not CommitPending then
  begin
    CommitPending:=PostMessage(NotifyWnd, WM_COMMITVALUES, 0, 0);
    if not CommitPending then
      CommitValues;
  end;
end;

procedure TConfig.CommitValues;
begin
  CommitPending:=false;
  if DMXOutput<>nil then
    DMXOutput.SetValues(DMXValues);
end;

procedure TConfig.NotifyWndProc(var Msg:TMessage);
begin
  case Msg.Msg of
    WM_COMMITVALUES: CommitValues;
    WM_DMXSENDERSTATUS:
    begin
      // Nachrichten eines bereits beendeten Threads ignorieren
      if (DMXOutput=nil) or (Msg.LParam<>Integer(DMXOutput)) then exit;
      case Msg.WParam of
        DMXSTATUS_CONNECTED:
        begin
          statuslabel.Caption:='Verbunden mit COM'+inttostr(comportnumber);
          statuslabel.Font.Color:=clGreen;
        end;
        DMXSTATUS_ERROR:
        begin
          statuslabel.Caption:='Verbindungsproblem!';
          statuslabel.Font.Color:=clRed;
        end;
      else
        statuslabel.Caption:='Nicht verbunden...';
        statuslabel.Font.Color:=clRed;
      end;
    end;
  else
    Msg.Result:=DefWindowProc(NotifyWnd, Msg.Msg, Msg.WParam, Msg.LParam);
  end;
end;

procedure TConfig.input_number(var pos:integer; var s:string);
var
  i:integer;
begin
  i:=1;
  while i<=length(s) do
    begin
      if (s[i]<'0') or (s[i]>'9') then
        begin
          delete(s,i,1);
          dec(pos);
        end
      else
        inc(i);
    end;
end;

procedure TConfig.Edit2Change(Sender: TObject);
var
  s:string;
  i:integer;
begin
  s:=TEdit(Sender).text;
  i:=TEdit(Sender).selstart;
  input_number(i,s);
  TEdit(Sender).text:=s;
  TEdit(Sender).selstart:=i;
  edit2.Color:=$00BBBBFF;
end;

procedure TConfig.Edit2KeyUp(Sender: TObject; var Key: Word;
  Shift: TShiftState);
var
  LReg:TRegistry;
begin
  if key=vk_return then
  begin
    edit2.Color:=clWindow;

    if (strtoint(Edit2.Text)<25) then
    begin
      showmessage('Die von Ihnen gewählte Timerzeit ('+Edit2.text+') liegt außerhalb des gültigen Bereichs (>=25ms). Ein niedrigerer Wert wird von Ihrem Interface nicht unterstützt.');
      Edit2.Text:='25';
    end;

    TimerInterval:=strtoint(Edit2.text);
    if DMXOutput<>nil then
      DMXOutput.Interval:=TimerInterval;

    LReg := TRegistry.Create;
    LReg.RootKey:=HKEY_CURRENT_USER;

    if LReg.OpenKey('Software', True) then
    begin
      if not LReg.KeyExists('PHOENIXstudios') then
        LReg.CreateKey('PHOENIXstudios');
      if LReg.OpenKey('PHOENIXstudios',true) then
      begin
        if not LReg.KeyExists('PC_DIMMER') then
          LReg.CreateKey('PC_DIMMER');
        if LReg.OpenKey('PC_DIMMER',true) then
        begin
          if not LReg.KeyExists(ExtractFileName(GetModulePath)) then
	          LReg.CreateKey(ExtractFileName(GetModulePath));
	        if LReg.OpenKey(ExtractFileName(GetModulePath),true) then
  	      begin
            LReg.WriteInteger('Timerspeed',TimerInterval);
          end;
        end;
      end;
    end;
    LReg.CloseKey;
    LReg.Free;
  end;
end;

procedure TConfig.ActivateCOMPort(portnumber: integer);
var
  i:integer;
  temp:String;
begin
  portchange.ItemIndex:=0;
  for i:=0 to portchange.items.count-1 do
  begin
    temp:=copy(portchange.Items[i],4,2);
    if temp[2]=' ' then
    begin
      // einstellig
      if portnumber=strtoint(temp[1]) then
      begin
        portchange.ItemIndex:=i;
        break;
      end;
    end else
    begin
      // zweistellig
      if portnumber=strtoint(temp) then
      begin
        portchange.ItemIndex:=i;
        break;
      end;
    end;
  end;
end;

procedure TConfig.portchangeSelect(Sender: TObject);
var
  LReg:TRegistry;
  temp:string;
begin
  if portchange.Items.Count > 0 then
  begin
    temp:=copy(portchange.Items[portchange.Itemindex],4,2);
    if temp[2]=' ' then
      comportnumber:=strtoint(temp[1])
    else
      comportnumber:=strtoint(temp);

    statuslabel.Caption:='Verbinde mit COM'+inttostr(comportnumber)+'...';
    statuslabel.Font.Color:=clWindowText;
    StartSender; // Ergebnis wird per WM_DMXSENDERSTATUS gemeldet

    LReg := TRegistry.Create;
    LReg.RootKey:=HKEY_CURRENT_USER;

    if LReg.OpenKey('Software', True) then
    begin
      if not LReg.KeyExists('PHOENIXstudios') then
        LReg.CreateKey('PHOENIXstudios');
      if LReg.OpenKey('PHOENIXstudios',true) then
      begin
        if not LReg.KeyExists('PC_DIMMER') then
          LReg.CreateKey('PC_DIMMER');
        if LReg.OpenKey('PC_DIMMER',true) then
        begin
          if not LReg.KeyExists(ExtractFileName(GetModulePath)) then
            LReg.CreateKey(ExtractFileName(GetModulePath));
          if LReg.OpenKey(ExtractFileName(GetModulePath),true) then
          begin
            LReg.WriteInteger('COMPort',comportnumber);
          end;
        end;
      end;
    end;
    LReg.CloseKey;
    LReg.Free;
  end;
end;

procedure Tconfig.startup;
const
  GUID_DEVINTERFACE_COMPORT: TGUID                = '{86e0d1e0-8089-11d0-9ce4-08003e301f73}';
  GUID_DEVINTERFACE_SERENUM_BUS_ENUMERATOR: TGUID = '{4D36E978-E325-11CE-BFC1-08002BE10318}';
var
  PnPHandle: HDEVINFO;
  DevData: TSPDevInfoData;
  DeviceInterfaceData: TSPDeviceInterfaceData;
  FunctionClassDeviceData: PSPDeviceInterfaceDetailData;
  Success: LongBool;
  Devn: Integer;
  BytesReturned: DWORD;
  SerialGUID: TGUID;
  Inst: DEVINST;
  RegKey: HKEY;
  RegBuffer: array [0..1023] of Char;
  RegSize, RegType: DWORD;
  FriendlyName: string;
  PortName: string;
  DeviceDescription: string;
  Bus: string;

  LReg:TRegistry;
  serialport:integer;
  i:integer;
  TestHandle : integer;
begin
{
  // these API conversions are loaded dynamically by default
  LoadSetupApi;
  LoadConfigManagerApi;
}

	shutdown:=false;
	issending:=false;

  LReg := TRegistry.Create;
  LReg.RootKey:=HKEY_CURRENT_USER;

  serialport:=2;

  if LReg.OpenKey('Software', True) then
  begin
    if not LReg.KeyExists('PHOENIXstudios') then
      LReg.CreateKey('PHOENIXstudios');
    if LReg.OpenKey('PHOENIXstudios',true) then
    begin
      if not LReg.KeyExists('PC_DIMMER') then
        LReg.CreateKey('PC_DIMMER');
      if LReg.OpenKey('PC_DIMMER',true) then
	    begin
        if not LReg.KeyExists(ExtractFileName(GetModulePath)) then
	        LReg.CreateKey(ExtractFileName(GetModulePath));
	      if LReg.OpenKey(ExtractFileName(GetModulePath),true) then
	      begin
	        if not LReg.ValueExists('COMPort') then
	          LReg.WriteInteger('COMPort',2);
	        serialport:=LReg.ReadInteger('COMPort');
	        if not LReg.ValueExists('Timerspeed') then
            LReg.WriteInteger('Timerspeed',DMX_MININTERVAL);
	        TimerInterval:=LReg.ReadInteger('Timerspeed');
          if TimerInterval<=25 then
            TimerInterval:=25;
	        if not LReg.ValueExists('Send always') then
            LReg.WriteBool('Send always',false);
	        sendalwayscheck.Checked:=LReg.ReadBool('Send always');
	      end;
 			end;
    end;
  end;
  LReg.CloseKey;
  LReg.Free;

  StopSender; // sonst wäre der eigene Port bei der folgenden Suche belegt
//{
// COM-Ports von 1 bis 16 abklappern
	portchange.Clear;
	for i:=1 to 16 do
	begin
	  TestHandle := CreateFile(PChar('\\.\COM'+IntToStr(i)),GENERIC_READ or GENERIC_WRITE,0,nil,OPEN_EXISTING,FILE_FLAG_OVERLAPPED,LongInt(0));
	  if (TestHandle > 0) then
	  begin
	    portchange.Items.Add('COM'+inttostr(i));
	    CloseHandle(TestHandle);
	  end;
	end;
//}
{
  // enumerate all serial devices (COM port devices)
    SerialGUID := GUID_DEVINTERFACE_COMPORT;
//    SerialGUID := GUID_DEVINTERFACE_SERENUM_BUS_ENUMERATOR;
  PnPHandle := SetupDiGetClassDevs(@SerialGUID, nil, 0, DIGCF_PRESENT or DIGCF_DEVICEINTERFACE);
  if PnPHandle = Pointer(INVALID_HANDLE_VALUE) then
    Exit;
  portchange.Items.BeginUpdate;
  portchange.Items.Clear;
  Devn := 0;
  repeat
    DeviceInterfaceData.cbSize := SizeOf(TSPDeviceInterfaceData);
    Success := SetupDiEnumDeviceInterfaces(PnPHandle, nil, SerialGUID, Devn, DeviceInterfaceData);
    if Success then
    begin
      TestHandle := CreateFile(PChar('\\.\COM'+IntToStr(Devn+1)),GENERIC_READ or GENERIC_WRITE,0,nil,OPEN_EXISTING,FILE_FLAG_OVERLAPPED,LongInt(0));
//    	if (TestHandle > 0) then
      begin
        DevData.cbSize := SizeOf(DevData);
        BytesReturned := 0;
        // get size required for call
        SetupDiGetDeviceInterfaceDetail(PnPHandle, @DeviceInterfaceData, nil, 0, BytesReturned, @DevData);
        if (BytesReturned <> 0) and (GetLastError = ERROR_INSUFFICIENT_BUFFER) then
        begin
          // allocate buffer and initialize it for call
          FunctionClassDeviceData := AllocMem(BytesReturned);
          FunctionClassDeviceData.cbSize := SizeOf(TSPDeviceInterfaceDetailData);

          if SetupDiGetDeviceInterfaceDetail(PnPHandle, @DeviceInterfaceData,
            FunctionClassDeviceData, BytesReturned, BytesReturned, @DevData) then
          begin
            // gives the friendly name of the device as shown in Device Manager
            FriendlyName := GetRegistryPropertyString(PnPHandle, DevData, SPDRP_FRIENDLYNAME);
            // gives a device description
            DeviceDescription := GetRegistryPropertyString(PnPHandle, DevData, SPDRP_DEVICEDESC);
            // now try to get the assigned COM port name
            RegKey := SetupDiOpenDevRegKey(PnPHandle, DevData, DICS_FLAG_GLOBAL, 0, DIREG_DEV, KEY_READ);
            RegType := REG_SZ;
            RegSize := SizeOf(RegBuffer);
            RegQueryValueEx(RegKey, 'PortName', nil, @RegType, @RegBuffer[0], @RegSize);
            RegCloseKey(RegKey);
            PortName := RegBuffer;
            Inst := DevData.DevInst;
            CM_Get_Parent(Inst, Inst, 0);
            Bus := ExtractBus(GetDeviceID(Inst));
            portchange.Items.Add(PortName + ' (' + DeviceDescription + ', ' + Bus+')');
          end;
          FreeMem(FunctionClassDeviceData);
        end;
      end;
	    CloseHandle(TestHandle);
    end;
    Inc(Devn);
  until not Success;
  SetupDiDestroyDeviceInfoList(PnPHandle);
  portchange.Items.EndUpdate;
}

  ActivateCOMPort(serialport);

  if portchange.Items.Count > 0 then
  begin
    portchangeSelect(nil);
    portchange.Visible:=true;
  end else
    portchange.Visible:=false;

{
  // unload API conversions
  UnloadSetupApi;
  UnloadConfigManagerApi;
}
end;

procedure TConfig.sendalwayscheckMouseUp(Sender: TObject;
  Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
var
  LReg:TRegistry;
begin
    if DMXOutput<>nil then
      DMXOutput.SendAlways:=sendalwayscheck.Checked;

    LReg := TRegistry.Create;
    LReg.RootKey:=HKEY_CURRENT_USER;

    if LReg.OpenKey('Software', True) then
    begin
      if not LReg.KeyExists('PHOENIXstudios') then
        LReg.CreateKey('PHOENIXstudios');
      if LReg.OpenKey('PHOENIXstudios',true) then
      begin
        if not LReg.KeyExists('PC_DIMMER') then
          LReg.CreateKey('PC_DIMMER');
        if LReg.OpenKey('PC_DIMMER',true) then
        begin
          if not LReg.KeyExists(ExtractFileName(GetModulePath)) then
	          LReg.CreateKey(ExtractFileName(GetModulePath));
	        if LReg.OpenKey(ExtractFileName(GetModulePath),true) then
  	      begin
            LReg.WriteBool('Send always',sendalwayscheck.Checked);
          end;
        end;
      end;
    end;
    LReg.CloseKey;
    LReg.Free;
end;

end.
