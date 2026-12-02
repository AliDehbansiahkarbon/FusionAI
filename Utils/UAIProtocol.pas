unit UAIProtocol;

interface

uses
  System.SysUtils, System.Classes, System.JSON, System.StrUtils, UAICommon;

const
  // OpenAI reasoning models count reasoning in max_completion_tokens; OpenAI advises
  // reserving at least 25,000 tokens. Applied on the official endpoint, only when the
  // shared limit still has its historical default (an explicit choice is kept).
  CReasoningMinOutputTokens = 25000;
  CLegacyDefaultMaxTokens = 2048; // UConsts.DefaultMaxToken, not used here to keep this unit standalone
  // Claude requires max_tokens. This is a ceiling, not a target; with the plugin's HTTP
  // timeout a very long answer can still time out first.
  CClaudeDefaultMaxTokens = 16000;

function BuildOpenAIRequest(const ARequest: TProviderRequest; const ASettings: TAIProviderSetting): TJSONObject;
function BuildClaudeRequest(const ARequest: TProviderRequest): TJSONObject;
function ExtractClaudeText(ARoot: TJSONObject): string;
// Returns the text, with a notice appended when the provider stopped early.
// Raises only when the provider stopped early without any text.
function CheckCompletion(const AReason, AText: string): string;

implementation

function BuildOpenAIRequest(const ARequest: TProviderRequest; const ASettings: TAIProviderSetting): TJSONObject;
var
  LMessages: TJSONArray;
  LClassicModel: Boolean;
  LOfficialEndpoint: Boolean;
begin
  Result := TJSONObject.Create;
  try
    LMessages := TJSONArray.Create;
    Result.AddPair('messages', LMessages);
    LMessages.AddElement(TJSONObject.Create.AddPair('role', 'user').AddPair('content', ARequest.QuestionText));
    Result.AddPair('model', ARequest.ModelId);
    LOfficialEndpoint := (Trim(ASettings.BaseURL) = '') or ContainsText(ASettings.BaseURL, 'api.openai.com');
    // Custom OpenAI-compatible servers (DeepSeek, LM Studio, vLLM...) keep the classic
    // fields they expect. On the official endpoint, only known chat models are classic.
    LClassicModel := (not LOfficialEndpoint) or StartsText('gpt-3.5', ARequest.ModelId) or
      StartsText('gpt-4', ARequest.ModelId) or StartsText('chatgpt-4o', ARequest.ModelId);
    if ARequest.MaxTokens > 0 then
    begin
      if LClassicModel then
        Result.AddPair('max_tokens', TJSONNumber.Create(ARequest.MaxTokens))
      else if (ARequest.MaxTokens = CLegacyDefaultMaxTokens) and
        not ContainsText(ARequest.ModelId, '-chat') then
        // Official endpoint only (custom servers take the classic branch above).
        // The untouched default would be spent on reasoning before any visible text.
        // '-chat' models are not reasoning models and have a lower output limit.
        Result.AddPair('max_completion_tokens', TJSONNumber.Create(CReasoningMinOutputTokens))
      else
        Result.AddPair('max_completion_tokens', TJSONNumber.Create(ARequest.MaxTokens));
    end;
    // Reasoning models default to reasoning on. Omit sampling parameters for them,
    // including unrecognised future model IDs, rather than guessing by generation.
    if LClassicModel then
    begin
      if ARequest.Temperature >= 0 then
        Result.AddPair('temperature', TJSONNumber.Create(ARequest.Temperature));
      if ASettings.TopP > 0 then
        Result.AddPair('top_p', TJSONNumber.Create(ASettings.TopP));
    end;
  except
    Result.Free;
    raise;
  end;
end;

function BuildClaudeRequest(const ARequest: TProviderRequest): TJSONObject;
var
  LMessages: TJSONArray;
  LMaxTokens: Integer;
begin
  Result := TJSONObject.Create;
  try
    LMessages := TJSONArray.Create;
    Result.AddPair('messages', LMessages);
    LMessages.AddElement(TJSONObject.Create.AddPair('role', 'user').AddPair('content', ARequest.QuestionText));
    Result.AddPair('model', ARequest.ModelId);
    LMaxTokens := ARequest.MaxTokens;
    if LMaxTokens <= 0 then
      LMaxTokens := CClaudeDefaultMaxTokens // no Claude-specific limit configured
    else if LMaxTokens < 128 then
      LMaxTokens := 128;
    Result.AddPair('max_tokens', TJSONNumber.Create(LMaxTokens));
    // Sampling fields are deliberately absent: Claude Sonnet 5 rejects non-default values,
    // and Claude 4.x models reject temperature and top_p sent together.
  except
    Result.Free;
    raise;
  end;
end;

function ExtractClaudeText(ARoot: TJSONObject): string;
var
  LContent: TJSONValue;
  LBlock: TJSONValue;
  LObject: TJSONObject;
  I: Integer;
begin
  Result := '';
  if not Assigned(ARoot) then
    Exit;
  LContent := ARoot.Values['content'];
  if not (LContent is TJSONArray) then
    Exit;
  for I := 0 to TJSONArray(LContent).Count - 1 do
  begin
    LBlock := TJSONArray(LContent).Items[I];
    if LBlock is TJSONObject then
    begin
      LObject := TJSONObject(LBlock);
      if LObject.GetValue<string>('type', '') = 'text' then
        Result := Result + LObject.GetValue<string>('text', '');
    end;
  end;
  Result := Trim(Result);
end;

function CheckCompletion(const AReason, AText: string): string;
var
  LNotice: string;
begin
  Result := AText;
  LNotice := '';
  if SameText(AReason, 'length') or SameText(AReason, 'max_tokens') or
     SameText(AReason, 'model_context_window_exceeded') then
    LNotice := 'Incomplete response: output or context limit reached. ' +
      'Increase the token limit if appropriate.'
  else if SameText(AReason, 'refusal') or SameText(AReason, 'content_filter') or SameText(AReason, 'SAFETY') or
     SameText(AReason, 'RECITATION') or SameText(AReason, 'BLOCKLIST') or SameText(AReason, 'PROHIBITED_CONTENT') then
    LNotice := 'The provider stopped the response (' + AReason + ').';

  if LNotice = '' then
    Exit;
  if Trim(AText) = '' then
    raise Exception.Create(LNotice);
  Result := AText + sLineBreak + sLineBreak + '[' + LNotice + ']';
end;

end.
