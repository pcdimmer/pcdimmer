unit DimmerEngine;

{
  Dimmerkernel des PC_DIMMER, losgelöst von allen Fenstern.

  TDimmerEngine verwaltet die laufenden Dimmvorgänge ("Jobs") und berechnet je Zeitschritt (Tick) die neuen Kanalwerte.
  TDeviceMap beantwortet die Frage, welches Gerät auf einem Kanal liegt und welche Funktion (PAN, DIMMER, ...) dieser hat,
  ohne dass für jeden Kanal sämtliche Geräte mit Stringvergleichen durchsucht werden müssen.

  Diese Unit darf keine Fenster oder sonstige VCL-Objekte verwenden.

  Nach StartThread laufen die Zeitschritte in einem eigenen Thread. Dabei gilt:
  - Der Thread ruft niemals Funktionen des Hauptprogramms oder der Plugins auf. Er verändert nur die Kanaldaten und merkt
    sich, welche Kanäle sich geändert haben. Das Hauptprogramm holt diese Änderungen mit FetchChanges gesammelt ab.
  - Alle Methoden, die Jobs oder Kanalwerte verändern, sind über Lock/Unlock geschützt. Einzelne Kanalwerte dürfen jederzeit
    ohne Sperre gelesen werden. Wer den Speicher der Kanaldaten verschiebt (setlength), muss Lock/Unlock verwenden.
  - Jobs für Audio und Befehle lösen Ereignisse aus, die Fenster bedienen. Sie gehören daher in eine zweite Instanz ohne
    Thread, deren Tick vom Hauptprogramm aufgerufen wird.
}

interface

uses
  Windows, SysUtils, Classes, Math, MMSystem;

const
  EngineMaxChannel=8192; // muss der Konstante "chan" aus GlobaleKonstanten.inc entsprechen
  EngineMaxRes=255;

  // Arten von Jobs
  jtChannel=0; // Normaler Lichtkanal
  jtAudio=1;   // Audiodateilautstärke
  jtCommand=2; // Szenenbefehl

  // Funktion eines Gerätekanals
  ckOther=0;
  ckDimmer=1;
  ckColor=2; // R,G,B,A,W,UV,C,M,Y
  ckPan=3;
  ckPanFine=4;
  ckTilt=5;
  ckTiltFine=6;

  // Art der Änderung eines Kanals, siehe FetchChanges
  cfValue=1;    // neuer Kanalwert
  cfFinished=2; // Endwert erreicht, Fenster aktualisieren
  cfStarted=4;  // verzögerter Dimmvorgang wurde gestartet (StartValue, EndValue und Fadetime sind gültig)

  ColorChannelNames:array[0..8] of string[2]=('r','g','b','a','w','uv','c','m','y');

type
  PDimmerKernelChannel = ^TDimmerKernelChannel;
  TDimmerKernelChannel = Record
    ChannelType:Byte; // siehe jtChannel, jtAudio, jtCommand
    Index:Integer;
    IndexGUID:TGUID;
    BefehlTyp:TGUID;
    Start:boolean;
    channel:Word;
    SetStartvalue:boolean;
    channel_startvalue:Word;
    channel_endvalue:Word;
    channel_fadetime:Cardinal;
    channel_delay:Cardinal;
    channel_steps:Word;
    channel_increase:Cardinal;
    CurrentValue:Word;
    DeleteChannel:Boolean;
    DontSetValues:Boolean;
    IsDelayedChan:Boolean;
    IsPanTiltChannel:Boolean;
    FineChannel:Word;
    FadeDirection:Byte;

    // Verkettung aller Jobs des gleichen Kanals (nur jtChannel)
    PrevJob, NextJob:PDimmerKernelChannel;
  end;

  PEngineBytes = ^TEngineBytes;
  TEngineBytes = array[1..EngineMaxChannel] of byte;
  PEngineSingles = ^TEngineSingles;
  TEngineSingles = array[1..EngineMaxChannel] of Single;
  PEngineOutput = ^TEngineOutput;
  TEngineOutput = array of byte;

  TEngineChange = record
    Channel:integer;
    Flags:byte; // Kombination aus cfXXX
    StartValue, EndValue:byte;
    Fadetime:Cardinal;
  end;
  TEngineChanges = array of TEngineChange;
  TEngineJobList = array of TDimmerKernelChannel;

  TEngineJobEvent = procedure(Job:PDimmerKernelChannel) of object;

  TDimmerEngine = class;

  TDimmerThread = class(TThread)
  private
    FEngine:TDimmerEngine;
  protected
    procedure Execute; override;
  public
    constructor Create(Engine:TDimmerEngine);
  end;

  TDimmerEngine = class
  private
    FLock:TRTLCriticalSection;
    FWakeEvent:THandle;
    FThread:TDimmerThread;
    FPaused:boolean;

    // Kanäle mit noch nicht abgeholten Änderungen
    FPending:array[1..EngineMaxChannel] of TEngineChange;
    FListed:array[1..EngineMaxChannel] of boolean;
    FPendingList:array[0..EngineMaxChannel-1] of Word;
    FPendingCount:integer;

    FJobs:array of PDimmerKernelChannel; // Kapazität, belegt sind nur die ersten FJobCount Einträge
    FJobCount:integer;
    FFirstJob:array[1..EngineMaxChannel] of PDimmerKernelChannel;
    FInTick:boolean;
    FResolution:Cardinal;

    FOnAudioJob:TEngineJobEvent;
    FOnCommandJob:TEngineJobEvent;

    function GetJob(Index:integer):PDimmerKernelChannel;
    procedure LinkJob(Job:PDimmerKernelChannel);
    procedure UnlinkJob(Job:PDimmerKernelChannel);
    procedure CollectGarbage;
    procedure CancelJobs(Channel:integer; ExceptJob:PDimmerKernelChannel);
    procedure MarkChange(Channel:integer; Flag:byte);
    procedure SetChannelValue(Channel, Value:integer);
    procedure SetPaused(Value:boolean);
    procedure StartDelayedFade(Job:PDimmerKernelChannel);
    function LimitValue(Channel, Value:integer):integer;
    procedure ProcessChannelJob(Job:PDimmerKernelChannel);
    function ApplyDimmcurve(Curve:byte; Highres:Single; actualvalue, startvalue, endvalue:integer):Single;
  public
    // Verweise auf die Kanaldaten des Hauptprogramms
    ChannelValue, ChannelEndvalue, ChannelDimmcurve, ChannelMinValue, ChannelMaxValue:PEngineBytes;
    ChannelValueHighres:PEngineSingles;
    OutputData:PEngineOutput; // invertierte Werte (data.ch)

    Resolution:Cardinal; // Zeitschritt des Threads in ms
    TickTime:Single;     // Rechenzeit des letzten Zeitschritts des Threads in Sekunden

    constructor Create;
    destructor Destroy; override;

    procedure Lock;
    procedure Unlock;
    procedure StartThread;
    procedure StopThread; // kehrt erst zurück, wenn der Thread beendet ist

    // Setzt einen Kanal sofort und beendet dessen laufende Dimmvorgänge. Die Ausgabe übernimmt der Aufrufer
    procedure SetImmediate(Channel, Value:integer);
    procedure AddFade(Job:PDimmerKernelChannel);                     // Startwert setzen und Job übergeben
    function FetchChanges(var Changes:TEngineChanges):integer;       // liefert die Anzahl der geänderten Kanäle
    procedure CopyJobs(var List:TEngineJobList);                     // hängt eine Kopie aller Jobs an die Liste an

    function NewJob(ChannelType:byte):PDimmerKernelChannel; // liefert einen vollständig mit 0 initialisierten Job
    procedure AddJob(Job:PDimmerKernelChannel);             // übergibt den Job an den Kernel
    procedure CancelChannel(Channel:integer);               // beendet alle laufenden (nicht verzögerten) Jobs eines Kanals
    procedure CancelAll;                                    // beendet alle Jobs
    procedure Tick(Resolution:Cardinal);                    // einen Zeitschritt ausführen (Resolution in ms)

    function StepCount(Job:PDimmerKernelChannel):integer;   // Anzahl der Zeitschritte eines Dimmvorgangs (mindestens 1)

    property JobCount:integer read FJobCount;
    property Jobs[Index:integer]:PDimmerKernelChannel read GetJob;

    property Paused:boolean read FPaused write SetPaused; // nach dem Setzen läuft garantiert kein Zeitschritt mehr

    // nur für Jobs der Arten jtAudio und jtCommand
    property OnAudioJob:TEngineJobEvent read FOnAudioJob write FOnAudioJob;
    property OnCommandJob:TEngineJobEvent read FOnCommandJob write FOnCommandJob;
  end;

  TDeviceMapEntry = record
    Device:integer; // Index im Array "devices"
    Offset:integer; // Kanal innerhalb des Gerätes
    Kind:byte;      // ckXXX
    Next:integer;   // nächstes Gerät auf dem gleichen Kanal oder -1
  end;

  TDeviceMapInfo = record
    Pan, Tilt, PanFine, TiltFine:integer; // Kanal innerhalb des Gerätes oder -1
    Colors:array[0..8] of integer;        // erster Kanal je Farbe innerhalb des Gerätes oder -1, siehe ColorChannelNames
    Refreshing:boolean;                   // Farbkanäle werden gerade neu ausgegeben (Schutz vor Endlosrekursion)
  end;

  TDeviceMap = class
  private
    FFirst, FLast:array[1..EngineMaxChannel] of integer;
    FEntryCount:integer;
  public
    Entries:array of TDeviceMapEntry;
    Devices:array of TDeviceMapInfo;

    constructor Create;
    procedure Clear(DeviceCount:integer);
    // Kanäle müssen in aufsteigender Gerätereihenfolge hinzugefügt werden
    procedure AddChannel(Device, Startaddress, Offset:integer; const ChannelType:ShortString);
    function First(Address:integer):integer; // Index in Entries oder -1
  end;

implementation

constructor TDimmerThread.Create(Engine:TDimmerEngine);
begin
  inherited Create(true);
  FEngine:=Engine;
  // Höher als die Oberfläche, damit Dimmvorgänge auch bei ausgelasteter Oberfläche weiterlaufen
  Priority:=tpHigher;
end;

procedure TDimmerThread.Execute;
var
  Frequency, Counter:int64;
  Step, Now, NextTick, Duration:double; // in ms

  function GetMs:double;
  begin
    QueryPerformanceCounter(Counter);
    Result:=Counter*1000/Frequency;
  end;
begin
  QueryPerformanceFrequency(Frequency);
  timeBeginPeriod(1);
  try
    NextTick:=GetMs;
    while not Terminated do
    begin
      Step:=FEngine.Resolution;
      if Step<1 then Step:=1;

      if FEngine.FPaused or (FEngine.FJobCount=0) then
      begin
        // Nichts zu tun: schlafen, bis ein neuer Job eintrifft
        FEngine.TickTime:=0;
        WaitForSingleObject(FEngine.FWakeEvent, INFINITE);
        NextTick:=GetMs+Step;
        continue;
      end;

      Now:=GetMs;
      if Now<NextTick then
      begin
        WaitForSingleObject(FEngine.FWakeEvent, max(1, trunc(NextTick-Now)));
        continue;
      end;

      FEngine.Tick(round(Step));
      Duration:=GetMs-Now;
      FEngine.TickTime:=Duration/1000;

      // Verspätete Zeitschritte werden nachgeholt, damit Dimmvorgänge ihre eingestellte Zeit einhalten
      NextTick:=NextTick+Step;
      Now:=GetMs;
      if Now-NextTick>500 then
        NextTick:=Now+Step; // z.B. nach dem Energiesparmodus
      // Der Oberfläche in jedem Fall mindestens die Hälfte der Rechenzeit lassen
      if (Duration>Step/2) and (NextTick<Now+Duration) then
        NextTick:=Now+Duration;
    end;
  finally
    timeEndPeriod(1);
  end;
end;

////////////////////////////////////////////////////////////////////////////////

constructor TDimmerEngine.Create;
begin
  inherited;
  InitializeCriticalSection(FLock);
  FWakeEvent:=CreateEvent(nil, false, false, nil);
  Resolution:=20;
end;

destructor TDimmerEngine.Destroy;
var
  i:integer;
begin
  StopThread;
  for i:=0 to FJobCount-1 do
    Dispose(FJobs[i]);
  FJobCount:=0;
  setlength(FJobs, 0);
  CloseHandle(FWakeEvent);
  DeleteCriticalSection(FLock);
  inherited;
end;

procedure TDimmerEngine.Lock;
begin
  EnterCriticalSection(FLock);
end;

procedure TDimmerEngine.Unlock;
begin
  LeaveCriticalSection(FLock);
end;

procedure TDimmerEngine.StartThread;
begin
  if FThread<>nil then exit;
  FThread:=TDimmerThread.Create(self);
  FThread.Resume;
end;

procedure TDimmerEngine.StopThread;
begin
  if FThread=nil then exit;
  FThread.Terminate;
  SetEvent(FWakeEvent);
  FThread.WaitFor;
  FreeAndNil(FThread);
end;

procedure TDimmerEngine.SetPaused(Value:boolean);
begin
  Lock;
  FPaused:=Value;
  Unlock;
  SetEvent(FWakeEvent);
end;

// Merkt einen Kanal für FetchChanges vor. Darf nur innerhalb von Lock aufgerufen werden
procedure TDimmerEngine.MarkChange(Channel:integer; Flag:byte);
begin
  FPending[Channel].Flags:=FPending[Channel].Flags or Flag;
  if not FListed[Channel] then
  begin
    FListed[Channel]:=true;
    FPendingList[FPendingCount]:=Channel;
    inc(FPendingCount);
  end;
end;

function TDimmerEngine.FetchChanges(var Changes:TEngineChanges):integer;
var
  i, ch:integer;
begin
  Result:=0;
  if FPendingCount=0 then exit;

  Lock;
  try
    if length(Changes)<FPendingCount then
      setlength(Changes, FPendingCount);
    for i:=0 to FPendingCount-1 do
    begin
      ch:=FPendingList[i];
      FListed[ch]:=false;
      if FPending[ch].Flags<>0 then
      begin
        Changes[Result]:=FPending[ch];
        Changes[Result].Channel:=ch;
        FPending[ch].Flags:=0;
        inc(Result);
      end;
    end;
    FPendingCount:=0;
  finally
    Unlock;
  end;
end;

procedure TDimmerEngine.CopyJobs(var List:TEngineJobList);
var
  i, Offset:integer;
begin
  Lock;
  try
    Offset:=length(List);
    setlength(List, Offset+FJobCount);
    for i:=0 to FJobCount-1 do
    begin
      List[Offset+i]:=FJobs[i]^;
      List[Offset+i].PrevJob:=nil;
      List[Offset+i].NextJob:=nil;
    end;
  finally
    Unlock;
  end;
end;

procedure TDimmerEngine.SetImmediate(Channel, Value:integer);
begin
  if (Channel<1) or (Channel>EngineMaxChannel) then exit;

  Lock;
  try
    CancelJobs(Channel, nil);
    ChannelValue^[Channel]:=Value;
    ChannelEndvalue^[Channel]:=Value;
    if Channel<length(OutputData^) then
      OutputData^[Channel]:=EngineMaxRes-Value;
    // Ein noch nicht abgeholter älterer Wert ist damit überholt
    FPending[Channel].Flags:=FPending[Channel].Flags and not (cfValue or cfStarted);
  finally
    Unlock;
  end;
end;

procedure TDimmerEngine.AddFade(Job:PDimmerKernelChannel);
begin
  Lock;
  try
    if (Job^.channel>=1) and (Job^.channel<=EngineMaxChannel) then
    begin
      // Ohne vorgegebenen Startwert kann der Kanal seit dem Auslesen bereits weitergedimmt worden sein
      if Job^.SetStartvalue then
        ChannelValue^[Job^.channel]:=Job^.channel_startvalue
      else
        Job^.channel_startvalue:=ChannelValue^[Job^.channel];
    end;
    AddJob(Job);
  finally
    Unlock;
  end;
end;

function TDimmerEngine.GetJob(Index:integer):PDimmerKernelChannel;
begin
  if (Index>=0) and (Index<FJobCount) then
    Result:=FJobs[Index]
  else
    Result:=nil;
end;

function TDimmerEngine.NewJob(ChannelType:byte):PDimmerKernelChannel;
begin
  New(Result);
  FillChar(Result^, sizeof(Result^), 0);
  Result^.ChannelType:=ChannelType;
end;

procedure TDimmerEngine.AddJob(Job:PDimmerKernelChannel);
var
  WasEmpty:boolean;
begin
  if (Job^.ChannelType=jtChannel) and ((Job^.channel<1) or (Job^.channel>EngineMaxChannel)) then
  begin
    Dispose(Job);
    exit;
  end;
  if Job^.FineChannel>EngineMaxChannel then
    Job^.FineChannel:=0;

  Lock;
  try
    // Speicher blockweise anfordern, damit nicht jeder einzelne Kanal eine Umkopieraktion auslöst
    if FJobCount>=length(FJobs) then
      setlength(FJobs, length(FJobs)*2+64);
    WasEmpty:=(FJobCount=0);
    FJobs[FJobCount]:=Job;
    inc(FJobCount);
    LinkJob(Job);
  finally
    Unlock;
  end;
  if WasEmpty then
    SetEvent(FWakeEvent);
end;

procedure TDimmerEngine.LinkJob(Job:PDimmerKernelChannel);
begin
  Job^.PrevJob:=nil;
  Job^.NextJob:=nil;
  if Job^.ChannelType<>jtChannel then exit;

  Job^.NextJob:=FFirstJob[Job^.channel];
  if Job^.NextJob<>nil then
    Job^.NextJob^.PrevJob:=Job;
  FFirstJob[Job^.channel]:=Job;
end;

procedure TDimmerEngine.UnlinkJob(Job:PDimmerKernelChannel);
begin
  if Job^.ChannelType<>jtChannel then exit;

  if Job^.PrevJob<>nil then
    Job^.PrevJob^.NextJob:=Job^.NextJob
  else
    FFirstJob[Job^.channel]:=Job^.NextJob;
  if Job^.NextJob<>nil then
    Job^.NextJob^.PrevJob:=Job^.PrevJob;
end;

// Alle zum Löschen freigegebenen Jobs löschen
procedure TDimmerEngine.CollectGarbage;
var
  i:integer;
begin
  for i:=FJobCount-1 downto 0 do
  begin
    if FJobs[i]^.DeleteChannel then
    begin
      UnlinkJob(FJobs[i]);
      Dispose(FJobs[i]);
      // Letztes Element auf freiwerdenden Platz
      FJobs[i]:=FJobs[FJobCount-1];
      dec(FJobCount);
    end;
  end;
end;

// Gibt alle bereits laufenden Jobs eines Kanals zum Löschen frei
procedure TDimmerEngine.CancelJobs(Channel:integer; ExceptJob:PDimmerKernelChannel);
var
  Job:PDimmerKernelChannel;
begin
  if (Channel<1) or (Channel>EngineMaxChannel) then exit;

  Job:=FFirstJob[Channel];
  while Job<>nil do
  begin
    if (Job<>ExceptJob) and (Job^.channel_delay=0) then
    begin
      ChannelEndvalue^[Channel]:=ChannelValue^[Channel];
      Job^.DeleteChannel:=true;
    end;
    Job:=Job^.NextJob;
  end;
end;

procedure TDimmerEngine.CancelChannel(Channel:integer);
begin
  Lock;
  try
    CancelJobs(Channel, nil);
  finally
    Unlock;
  end;
end;

procedure TDimmerEngine.CancelAll;
var
  i:integer;
begin
  Lock;
  try
    for i:=0 to FJobCount-1 do
    begin
      if FJobs[i]^.ChannelType=jtChannel then
        ChannelEndvalue^[FJobs[i]^.channel]:=ChannelValue^[FJobs[i]^.channel];
      FJobs[i]^.DeleteChannel:=true;
    end;

    // Wird die Funktion durch einen gerade ausgeführten Job aufgerufen (z.B. durch einen Befehl), so darf dieser hier noch
    // nicht freigegeben werden. Das Löschen erfolgt dann am Ende des Zeitschritts.
    if not FInTick then
      CollectGarbage;
  finally
    Unlock;
  end;
end;

function TDimmerEngine.StepCount(Job:PDimmerKernelChannel):integer;
begin
  // Die Auflösung kann sich während eines Dimmvorgangs vergrößern. Division durch Null verhindern
  Result:=0;
  if FResolution>0 then
    Result:=Job^.channel_fadetime div FResolution;
  if Result<1 then
    Result:=1;
end;

procedure TDimmerEngine.Tick(Resolution:Cardinal);
var
  i:integer;
  Job:PDimmerKernelChannel;
begin
  Lock;
  try
    if FInTick or FPaused then exit;

    FInTick:=true;
    try
      FResolution:=Resolution;

      // Jobs, die während des Zeitschritts hinzukommen, werden erst beim nächsten Mal bearbeitet
      for i:=FJobCount-1 downto 0 do
      begin
        Job:=FJobs[i];
        if Job^.DeleteChannel then continue;

        if Job^.channel_delay>0 then
        begin
          // Delay noch vorhanden, also um einen Schritt dekrementieren
          if Job^.channel_delay<Resolution then
            Job^.channel_delay:=0
          else
            Job^.channel_delay:=Job^.channel_delay-Resolution;
        end else
        begin
          // Delay ist um. Jetzt Job verarbeiten
          try
            case Job^.ChannelType of
              jtChannel: ProcessChannelJob(Job);
              jtAudio: if Assigned(FOnAudioJob) then FOnAudioJob(Job) else Job^.DeleteChannel:=true;
              jtCommand: if Assigned(FOnCommandJob) then FOnCommandJob(Job) else Job^.DeleteChannel:=true;
            end;
          except
            // Ein fehlerhafter Job darf weder den Thread beenden noch die übrigen Dimmvorgänge aufhalten
            Job^.DeleteChannel:=true;
          end;
        end;
      end;
    finally
      FInTick:=false;
      CollectGarbage;
    end;
  finally
    Unlock;
  end;
end;

procedure TDimmerEngine.SetChannelValue(Channel, Value:integer);
begin
  if (Channel<1) or (Channel>EngineMaxChannel) then exit;

  ChannelValue^[Channel]:=Value;
  if Channel<length(OutputData^) then
    OutputData^[Channel]:=EngineMaxRes-Value;
  MarkChange(Channel, cfValue);
end;

function TDimmerEngine.LimitValue(Channel, Value:integer):integer;
begin
  Result:=Value;
  if Result<ChannelMinValue^[Channel] then
    Result:=ChannelMinValue^[Channel];
  if Result>ChannelMaxValue^[Channel] then
    Result:=ChannelMaxValue^[Channel];
end;

// Die Verzögerung eines Kanals ist abgelaufen -> eigentlichen Dimmvorgang starten
procedure TDimmerEngine.StartDelayedFade(Job:PDimmerKernelChannel);
var
  ch, startvalue, endvalue:integer;
  NewFade:PDimmerKernelChannel;
begin
  ch:=Job^.channel;
  endvalue:=LimitValue(ch, Job^.channel_endvalue);

  if Job^.SetStartvalue then
  begin
    startvalue:=LimitValue(ch, Job^.channel_startvalue);
    CancelJobs(ch, nil);
    ChannelEndvalue^[ch]:=startvalue;
    SetChannelValue(ch, startvalue);
  end;

  FPending[ch].StartValue:=Job^.channel_startvalue;
  FPending[ch].EndValue:=endvalue;

  if Job^.channel_fadetime<FResolution then
  begin
    CancelJobs(ch, nil);
    ChannelEndvalue^[ch]:=endvalue;
    SetChannelValue(ch, endvalue);
    FPending[ch].Fadetime:=0;
    MarkChange(ch, cfStarted or cfFinished);
  end else
  begin
    NewFade:=NewJob(jtChannel);
    NewFade^.channel:=ch;
    NewFade^.SetStartvalue:=Job^.SetStartvalue;
    NewFade^.channel_startvalue:=Job^.channel_startvalue;
    NewFade^.channel_endvalue:=endvalue;
    NewFade^.channel_fadetime:=Job^.channel_fadetime;
    NewFade^.IsPanTiltChannel:=Job^.IsPanTiltChannel;
    NewFade^.FineChannel:=Job^.FineChannel;
    FPending[ch].Fadetime:=Job^.channel_fadetime;
    MarkChange(ch, cfStarted);
    AddFade(NewFade);
  end;
end;

procedure TDimmerEngine.ProcessChannelJob(Job:PDimmerKernelChannel);
var
  ch, newvalue, actualvalue, startvalue, endvalue:integer;
  filtered:Single;
begin
  ch:=Job^.channel;

  if not Job^.DontSetValues then
  begin
    // Kanal ist das erste Mal an der Reihe (nach Ablauf des Delay oder bei Delay=0)
    Job^.DontSetValues:=true;

    // Zunächst alle anderen Jobs mit gleicher Adresse zum Löschen freigeben, sofern sie bereits dimmen
    CancelJobs(ch, Job);

    // Nun die neuen Dimmerwerte setzen
    if Job^.IsPanTiltChannel and (Job^.FineChannel>0) then
      ChannelValueHighres^[ch]:=ChannelValue^[ch]*257+ChannelValue^[Job^.FineChannel]
    else
      ChannelValueHighres^[ch]:=ChannelValue^[ch]*257;
    ChannelEndvalue^[ch]:=Job^.channel_endvalue;
    if Job^.IsPanTiltChannel and (Job^.FineChannel>0) then
      Job^.channel_steps:=round(Abs((ChannelValue^[ch]*257)+ChannelValue^[Job^.FineChannel]-(Job^.channel_endvalue*257)))
    else
      Job^.channel_steps:=round(Abs((ChannelValue^[ch]*257)-(Job^.channel_endvalue*257)));

    if Job^.IsDelayedChan then
    begin
      // Es wird ein neuer, unverzögerter Job erstellt. Daher kann dieser hier gelöscht werden
      if not Job^.SetStartvalue then
        Job^.channel_startvalue:=ChannelValue^[ch];
      StartDelayedFade(Job);
      Job^.DeleteChannel:=true;
    end;
  end;

  if Job^.DeleteChannel then exit;

  if Job^.channel_fadetime=0 then
  begin
    ChannelValueHighres^[ch]:=Job^.channel_endvalue*257;
    ChannelEndvalue^[ch]:=Job^.channel_endvalue;
    SetChannelValue(ch, Job^.channel_endvalue);
    Job^.DeleteChannel:=true;
    exit;
  end;

  if (trunc(ChannelValueHighres^[ch]/257)<ChannelEndvalue^[ch]) and ((Job^.FadeDirection=255) or (Job^.FadeDirection=0)) then
  begin
    // Nach oben Dimmen
    Job^.FadeDirection:=255;
    ChannelValueHighres^[ch]:=ChannelValueHighres^[ch]+(Job^.channel_steps/StepCount(Job));
    startvalue:=Job^.channel_startvalue;
    endvalue:=ChannelEndvalue^[ch];
  end else if (trunc(ChannelValueHighres^[ch]/257)>ChannelEndvalue^[ch]) and ((Job^.FadeDirection=128) or (Job^.FadeDirection=0)) then
  begin
    // Nach unten Dimmen
    Job^.FadeDirection:=128;
    ChannelValueHighres^[ch]:=ChannelValueHighres^[ch]-(Job^.channel_steps/StepCount(Job));
    startvalue:=ChannelEndvalue^[ch];
    endvalue:=Job^.channel_startvalue;
  end else
  begin
    // Ziel erreicht
    Job^.DeleteChannel:=true;
    startvalue:=ChannelEndvalue^[ch];
    endvalue:=Job^.channel_startvalue;
  end;
  if ChannelValueHighres^[ch]>65535 then
    ChannelValueHighres^[ch]:=65535;
  if ChannelValueHighres^[ch]<0 then
    ChannelValueHighres^[ch]:=0;
  actualvalue:=trunc(ChannelValueHighres^[ch]/257);

  filtered:=ApplyDimmcurve(ChannelDimmcurve^[ch], ChannelValueHighres^[ch], actualvalue, startvalue, endvalue);

  // Coarse-Kanal setzen
  newvalue:=trunc(filtered/257);
  if ChannelValue^[ch]<>newvalue then
    SetChannelValue(ch, newvalue);

  // Fine-Kanal, sofern vorhanden, setzen
  if Job^.IsPanTiltChannel and (Job^.FineChannel>0) and (Job^.FineChannel<=EngineMaxChannel) then
  begin
    newvalue:=trunc(frac(filtered/257)*256);
    if ChannelValue^[Job^.FineChannel]<>newvalue then
      SetChannelValue(Job^.FineChannel, newvalue);
  end;

  if not Job^.DeleteChannel then
  if ChannelValueHighres^[ch]=ChannelEndvalue^[ch] then
  begin
    MarkChange(ch, cfFinished);
    Job^.DeleteChannel:=true;
  end;
end;

function TDimmerEngine.ApplyDimmcurve(Curve:byte; Highres:Single; actualvalue, startvalue, endvalue:integer):Single;
const
  maxres=EngineMaxRes;
var
  channel_value_highresolution_filtered:Single;
begin
  channel_value_highresolution_filtered:=Highres; // Linear

  // Die Kurven 2-6 sowie 10 und 11 teilen durch (Endwert-Startwert). Bei identischen Werten linear bleiben.
  if not ((startvalue=endvalue) and (Curve in [2..6,10,11])) then
  case Curve of
    1: if Highres < 32768 then channel_value_highresolution_filtered:=0 else channel_value_highresolution_filtered:=65535; // Schalten
    2: // Viertel-Sinus
    begin
      //  sin((x/150)*(pi/2))*150+64-64*sin((x/150)*(pi/2))
      //  sin((actualvalue/endvalue)*(pi/2))*endvalue+startvalue-startvalue*sin((actualvalue/endvalue)*(pi/2))
      actualvalue:=round(((actualvalue-startvalue)/(endvalue-startvalue))*maxres);
      channel_value_highresolution_filtered:=round((sin((actualvalue/maxres)*(pi/2))*endvalue+startvalue-startvalue*sin((actualvalue/maxres)*(pi/2)))*257);
    end;
    3: // Viertel-Sinus Invertiert
    begin
      //  150-(sin(((150-x)/150)*(pi/2))*150+64-64*sin(((150-x)/150)*(pi/2)))+64
      //  endvalue-(sin(((endvalue-actualvalue)/endvalue)*(pi/2))*endvalue+startvalue-startvalue*sin(((endvalue-actualvalue)/endvalue)*(pi/2)))+startvalue
      actualvalue:=round(((actualvalue-startvalue)/(endvalue-startvalue))*maxres);
      channel_value_highresolution_filtered:=round((endvalue-(sin(((maxres-actualvalue)/maxres)*(pi/2))*endvalue+startvalue-startvalue*sin(((maxres-actualvalue)/maxres)*(pi/2)))+startvalue)*257);
    end;
    4:
    begin
      //  ((cos(((maxres*256-x)/maxres*256)*pi)+1)/2)*150+64-64*((cos(((maxres*256-x)/maxres*256)*pi)+1)/2)
      //  ((cos(((maxres*256-actualvalue)/maxres*256)*pi)+1)/2)*endvalue+startvalue-startvalue*((cos(((maxres*256-actualvalue)/maxres*256)*pi)+1)/2)
      actualvalue:=round(((actualvalue-startvalue)/(endvalue-startvalue))*maxres);
      channel_value_highresolution_filtered:=round((((cos(((maxres-actualvalue)/maxres)*pi)+1)/2)*endvalue+startvalue-startvalue*((cos(((maxres-actualvalue)/maxres)*pi)+1)/2))*257); // Halber Cosinus
    end;
    5:
    begin
      actualvalue:=round(((actualvalue-startvalue)/(endvalue-startvalue))*maxres);
      channel_value_highresolution_filtered:=round((power(((cos(power(((maxres-actualvalue)/maxres),2)*pi)+1)/2),4)*endvalue+startvalue-startvalue*power(((cos(power(((maxres-actualvalue)/maxres),2)*pi)+1)/2),4))*257); // Gestauchter halber Cosinus
    end;
    6:
    begin
      //  (((x-127)/25.266)^3+127)
      //  (power(((actualvalue-127)/25.266),3)+127)
      actualvalue:=round(((actualvalue-startvalue)/(endvalue-startvalue))*maxres);
      channel_value_highresolution_filtered:=round(((power(((actualvalue-127)/25.266),3)+127)/maxres*endvalue+startvalue-startvalue*(power(((actualvalue-127)/25.266),3)+127)/maxres)*257);
    end;
    7:
    begin
      if (actualvalue>=0) and (actualvalue<51) then channel_value_highresolution_filtered:=0;
      if (actualvalue>=51) and (actualvalue<102) then channel_value_highresolution_filtered:=51*257;
      if (actualvalue>=102) and (actualvalue<153) then channel_value_highresolution_filtered:=102*257;
      if (actualvalue>=153) and (actualvalue<204) then channel_value_highresolution_filtered:=153*257;
      if (actualvalue>=204) and (actualvalue<maxres*256) then channel_value_highresolution_filtered:=204*257;
      if (actualvalue>=255) then channel_value_highresolution_filtered:=255*257;
    end;
    8:
    begin
      //  x+sin(x/4)*10;
      //  round(actualvalue+sin(actualvalue/4)*10)
      channel_value_highresolution_filtered:=round((actualvalue+sin(actualvalue/4)*10)*257);
    end;
    9:
    begin
      //  x+sin(x/4)*10;
      //  round(actualvalue+sin(actualvalue/4)*40)
      channel_value_highresolution_filtered:=round((actualvalue+sin(actualvalue/4)*40)*257);
    end;
    10:
    begin
      // y:=round((log2((255-x)/255)/-8)*255)
      if actualvalue>=endvalue then // ">" verhindert den Logarithmus einer negativen Zahl
        channel_value_highresolution_filtered:=endvalue*257
      else
        channel_value_highresolution_filtered:=(log2(((endvalue-startvalue)-(actualvalue-startvalue))/(endvalue-startvalue))/-8)*(endvalue-startvalue)*257;
    end;
    11:
    begin
      // y:=round((((power(100,(x/500))-1)/(x-1)*x)/9.5)*255);      round(  (  (  (power(100,(x/500))-1)   /(x-1)*x)/9.5)*255)
      if actualvalue=endvalue then
        channel_value_highresolution_filtered:=endvalue*257
      else
      begin
        if (((actualvalue-startvalue)-1)=0) then
          channel_value_highresolution_filtered:=0
        else
          channel_value_highresolution_filtered:=(((power(100,((actualvalue-startvalue)/500))-1)/((actualvalue-startvalue)-1)*(actualvalue-startvalue))/9.5)*(endvalue-startvalue)*257;
      end;
    end;
  end;

  if channel_value_highresolution_filtered>65535 then channel_value_highresolution_filtered:=65535;
  if channel_value_highresolution_filtered<0 then channel_value_highresolution_filtered:=0;
  Result:=channel_value_highresolution_filtered;
end;

////////////////////////////////////////////////////////////////////////////////

constructor TDeviceMap.Create;
begin
  inherited;
  Clear(0);
end;

procedure TDeviceMap.Clear(DeviceCount:integer);
var
  i,j:integer;
begin
  for i:=1 to EngineMaxChannel do
  begin
    FFirst[i]:=-1;
    FLast[i]:=-1;
  end;
  FEntryCount:=0;

  setlength(Devices, DeviceCount);
  for i:=0 to DeviceCount-1 do
  begin
    FillChar(Devices[i], sizeof(Devices[i]), 0);
    for j:=0 to 8 do
      Devices[i].Colors[j]:=-1;
    Devices[i].Pan:=-1;
    Devices[i].Tilt:=-1;
    Devices[i].PanFine:=-1;
    Devices[i].TiltFine:=-1;
  end;
end;

procedure TDeviceMap.AddChannel(Device, Startaddress, Offset:integer; const ChannelType:ShortString);
var
  Address, i:integer;
  Kind:byte;
  LowerType:ShortString;
begin
  Kind:=ckOther;
  // Alle hier relevanten Bezeichnungen haben höchstens 8 Zeichen
  if length(ChannelType)<=8 then
  begin
    LowerType:=ChannelType;
    for i:=1 to length(LowerType) do
      if LowerType[i] in ['A'..'Z'] then
        LowerType[i]:=chr(ord(LowerType[i])+32);

    if length(LowerType)<=2 then
    begin
      for i:=0 to 8 do
      begin
        if (LowerType=ColorChannelNames[i]) and (Devices[Device].Colors[i]<0) then Devices[Device].Colors[i]:=Offset;
        if ChannelType=ColorChannelNames[i] then Kind:=ckColor;
      end;
    end else
    begin
      if LowerType='pan' then Devices[Device].Pan:=Offset;
      if LowerType='tilt' then Devices[Device].Tilt:=Offset;
      if LowerType='panfine' then Devices[Device].PanFine:=Offset;
      if LowerType='tiltfine' then Devices[Device].TiltFine:=Offset;

      if ChannelType='dimmer' then Kind:=ckDimmer;
      if ChannelType='pan' then Kind:=ckPan;
      if ChannelType='panfine' then Kind:=ckPanFine;
      if ChannelType='tilt' then Kind:=ckTilt;
      if ChannelType='tiltfine' then Kind:=ckTiltFine;
    end;
  end;

  Address:=Startaddress+Offset;
  if (Address<1) or (Address>EngineMaxChannel) then exit;

  if FEntryCount>=length(Entries) then
    setlength(Entries, length(Entries)*2+256);
  Entries[FEntryCount].Device:=Device;
  Entries[FEntryCount].Offset:=Offset;
  Entries[FEntryCount].Kind:=Kind;
  Entries[FEntryCount].Next:=-1;
  if FLast[Address]>=0 then
    Entries[FLast[Address]].Next:=FEntryCount
  else
    FFirst[Address]:=FEntryCount;
  FLast[Address]:=FEntryCount;
  inc(FEntryCount);
end;

function TDeviceMap.First(Address:integer):integer;
begin
  if (Address>=1) and (Address<=EngineMaxChannel) then
    Result:=FFirst[Address]
  else
    Result:=-1;
end;

end.
