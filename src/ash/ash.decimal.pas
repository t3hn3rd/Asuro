unit ash.decimal;

interface

const
    ASH_DECIMAL_SCALE = 18;

type
    TAshDecimal = record
        Coefficient : sint64;
        Scale       : uint32;
    end;
    TAshDecimalBuffer = array[0..31] of char;

function DecimalLiteral(source : PChar; length : uint32) : Boolean;
function ParseDecimal(text : PChar; var number : TAshDecimal) : Boolean;
function DecimalText(var number : TAshDecimal; var buffer : TAshDecimalBuffer) : PChar;
function CompareDecimal(var left, right : TAshDecimal) : sint32;
function DecimalInteger(var number : TAshDecimal; var integerValue : sint64) : Boolean;
function DecimalOperation(operation : char; var left, right, resultValue : TAshDecimal) : Boolean;

implementation

function Magnitude(number : sint64) : uint64;
begin
    if number < 0 then Magnitude := uint64(-(number + 1)) + 1 else Magnitude := uint64(number);
end;

function PowerTen(scale : uint32) : uint64;
begin
    PowerTen := 1;
    while scale > 0 do begin
        PowerTen := PowerTen * 10;
        dec(scale);
    end;
end;

procedure Normalize(var number : TAshDecimal);
begin
    while (number.Scale > 0) and (number.Coefficient mod 10 = 0) do begin
        number.Coefficient := number.Coefficient div 10;
        dec(number.Scale);
    end;
end;

function SignedMagnitude(number : uint64; negative : Boolean; var coefficient : sint64) : Boolean;
var
    limit : uint64;

begin
    limit := uint64(High(sint64));
    if negative then inc(limit);
    if number > limit then exit(false);
    if negative then begin
        if number = limit then coefficient := Low(sint64)
        else coefficient := -sint64(number);
    end else coefficient := sint64(number);
    SignedMagnitude := true;
end;

function DecimalLiteral(source : PChar; length : uint32) : Boolean;
var
    index  : uint32;
    digits : uint32;
    start  : uint32;
    marker : Boolean;

begin
    DecimalLiteral := false;
    if (source = nil) or (length = 0) then exit;
    index := 0;
    if source[index] in ['+', '-'] then inc(index);
    digits := 0;
    marker := false;
    while (index < length) and (source[index] in ['0'..'9']) do begin
        inc(index);
        inc(digits);
    end;
    if (index < length) and (source[index] = '.') then begin
        marker := true;
        inc(index);
        while (index < length) and (source[index] in ['0'..'9']) do begin
            inc(index);
            inc(digits);
        end;
    end;
    if digits = 0 then exit;
    if (index < length) and (source[index] in ['e', 'E']) then begin
        marker := true;
        inc(index);
        if (index < length) and (source[index] in ['+', '-']) then inc(index);
        start := index;
        while (index < length) and (source[index] in ['0'..'9']) do inc(index);
        if index = start then exit;
    end;
    DecimalLiteral := marker and (index = length);
end;

function ParseDecimal(text : PChar; var number : TAshDecimal) : Boolean;
var
    magnitudeValue : uint64;
    limit          : uint64;
    digit          : uint32;
    digits         : uint32;
    scale          : sint32;
    exponent       : sint32;
    negative       : Boolean;
    fractional     : Boolean;
    exponentNeg    : Boolean;

begin
    ParseDecimal := false;
    if (text = nil) or (text^ = #0) then exit;
    negative := text^ = '-';
    if text^ in ['+', '-'] then inc(text);
    limit := uint64(High(sint64));
    if negative then inc(limit);
    magnitudeValue := 0;
    digits := 0;
    scale := 0;
    fractional := false;
    while text^ in ['0'..'9', '.'] do begin
        if text^ = '.' then begin
            if fractional then exit;
            fractional := true;
        end else begin
            digit := Ord(text^) - Ord('0');
            if magnitudeValue > (limit - digit) div 10 then exit;
            magnitudeValue := magnitudeValue * 10 + digit;
            inc(digits);
            if fractional then inc(scale);
        end;
        inc(text);
    end;
    if digits = 0 then exit;
    exponent := 0;
    if text^ in ['e', 'E'] then begin
        inc(text);
        exponentNeg := text^ = '-';
        if text^ in ['+', '-'] then inc(text);
        if not (text^ in ['0'..'9']) then exit;
        while text^ in ['0'..'9'] do begin
            if exponent > 100 then exit;
            exponent := exponent * 10 + Ord(text^) - Ord('0');
            inc(text);
        end;
        if exponentNeg then exponent := -exponent;
    end;
    if text^ <> #0 then exit;
    scale := scale - exponent;
    if magnitudeValue = 0 then scale := 0;
    while (scale > 0) and (magnitudeValue mod 10 = 0) do begin
        magnitudeValue := magnitudeValue div 10;
        dec(scale);
    end;
    if scale > ASH_DECIMAL_SCALE then exit;
    while scale < 0 do begin
        if magnitudeValue > limit div 10 then exit;
        magnitudeValue := magnitudeValue * 10;
        inc(scale);
    end;
    number.Scale := uint32(scale);
    ParseDecimal := SignedMagnitude(magnitudeValue, negative, number.Coefficient);
end;

function DecimalText(var number : TAshDecimal; var buffer : TAshDecimalBuffer) : PChar;
var
    digits : array[0..19] of char;
    mag    : uint64;
    count  : uint32;
    index  : uint32;
    output : uint32;

begin
    mag := Magnitude(number.Coefficient);
    count := 0;
    repeat
        digits[count] := char(Ord('0') + mag mod 10);
        inc(count);
        mag := mag div 10;
    until mag = 0;
    while count <= number.Scale do begin
        digits[count] := '0';
        inc(count);
    end;
    output := 0;
    if number.Coefficient < 0 then begin
        buffer[output] := '-';
        inc(output);
    end;
    index := count;
    while index > 0 do begin
        dec(index);
        if (number.Scale > 0) and (index + 1 = number.Scale) then begin
            buffer[output] := '.';
            inc(output);
        end;
        buffer[output] := digits[index];
        inc(output);
    end;
    buffer[output] := #0;
    DecimalText := @buffer[0];
end;

function CompareDecimal(var left, right : TAshDecimal) : sint32;
var
    a        : uint64;
    b        : uint64;
    divisorA : uint64;
    divisorB : uint64;
    wholeA   : uint64;
    wholeB   : uint64;
    order    : sint32;

begin
    if (left.Coefficient < 0) and (right.Coefficient >= 0) then exit(-1);
    if (right.Coefficient < 0) and (left.Coefficient >= 0) then exit(1);
    a := Magnitude(left.Coefficient);
    b := Magnitude(right.Coefficient);
    divisorA := PowerTen(left.Scale);
    divisorB := PowerTen(right.Scale);
    wholeA := a div divisorA;
    wholeB := b div divisorB;
    order := 0;
    if wholeA < wholeB then order := -1
    else if wholeA > wholeB then order := 1
    else begin
        a := a mod divisorA;
        b := b mod divisorB;
        if left.Scale < right.Scale then a := a * PowerTen(right.Scale - left.Scale)
        else if right.Scale < left.Scale then b := b * PowerTen(left.Scale - right.Scale);
        if a < b then order := -1 else if a > b then order := 1;
    end;
    if left.Coefficient < 0 then order := -order;
    CompareDecimal := order;
end;

function DecimalInteger(var number : TAshDecimal; var integerValue : sint64) : Boolean;
var
    mag       : uint64;
    divisor   : uint64;
    remainder : uint64;

begin
    divisor := PowerTen(number.Scale);
    mag := Magnitude(number.Coefficient);
    remainder := mag mod divisor;
    mag := mag div divisor;
    if (remainder > divisor - remainder) or ((remainder = divisor - remainder) and (mag mod 2 <> 0)) then inc(mag);
    DecimalInteger := SignedMagnitude(mag, number.Coefficient < 0, integerValue);
end;

function ScaleCoefficient(var number : TAshDecimal; scale : uint32) : Boolean;
begin
    while number.Scale < scale do begin
        if (number.Coefficient > High(sint64) div 10) or (number.Coefficient < Low(sint64) div 10) then exit(false);
        number.Coefficient := number.Coefficient * 10;
        inc(number.Scale);
    end;
    ScaleCoefficient := true;
end;

function NextDigit(var remainder : uint64; divisor : uint64) : uint32;
var
    sum   : uint64;
    index : uint32;

begin
    sum := 0;
    NextDigit := 0;
    for index := 1 to 10 do begin
        if sum >= divisor - remainder then begin
            sum := sum - (divisor - remainder);
            inc(NextDigit);
        end else sum := sum + remainder;
    end;
    remainder := sum;
end;

function DivideDecimal(var left, right, resultValue : TAshDecimal) : Boolean;
var
    dividend  : uint64;
    divisor   : uint64;
    quotient  : uint64;
    remainder : uint64;
    limit     : uint64;
    digit     : uint32;
    shift     : sint32;
    negative  : Boolean;

begin
    DivideDecimal := false;
    if right.Coefficient = 0 then exit;
    dividend := Magnitude(left.Coefficient);
    divisor := Magnitude(right.Coefficient);
    quotient := dividend div divisor;
    remainder := dividend mod divisor;
    negative := (left.Coefficient < 0) <> (right.Coefficient < 0);
    limit := uint64(High(sint64));
    if negative then inc(limit);
    shift := sint32(right.Scale) - sint32(left.Scale);
    resultValue.Scale := 0;
    if shift < 0 then resultValue.Scale := uint32(-shift);
    if quotient > limit then exit;
    while shift > 0 do begin
        digit := NextDigit(remainder, divisor);
        if quotient > (limit - digit) div 10 then exit;
        quotient := quotient * 10 + digit;
        dec(shift);
    end;
    while (remainder <> 0) and (resultValue.Scale < ASH_DECIMAL_SCALE) do begin
        if quotient > limit div 10 then break;
        digit := NextDigit(remainder, divisor);
        if quotient > (limit - digit) div 10 then exit;
        quotient := quotient * 10 + digit;
        inc(resultValue.Scale);
    end;
    if (remainder > divisor - remainder) or ((remainder = divisor - remainder) and (quotient mod 2 <> 0)) then begin
        if quotient = limit then exit;
        inc(quotient);
    end;
    if not SignedMagnitude(quotient, negative, resultValue.Coefficient) then exit;
    Normalize(resultValue);
    DivideDecimal := true;
end;

function DecimalOperation(operation : char; var left, right, resultValue : TAshDecimal) : Boolean;
var
    a        : TAshDecimal;
    b        : TAshDecimal;
    magA     : uint64;
    magB     : uint64;
    limit    : uint64;
    scale    : uint32;
    negative : Boolean;

begin
    DecimalOperation := false;
    if operation = '/' then exit(DivideDecimal(left, right, resultValue));
    a := left;
    b := right;
    if operation = '*' then begin
        magA := Magnitude(a.Coefficient);
        magB := Magnitude(b.Coefficient);
        negative := (a.Coefficient < 0) <> (b.Coefficient < 0);
        limit := uint64(High(sint64));
        if negative then inc(limit);
        resultValue.Scale := a.Scale + b.Scale;
        while (resultValue.Scale > 0) and (magA mod 10 = 0) and (magA <> 0) do begin
            magA := magA div 10;
            dec(resultValue.Scale);
        end;
        while (resultValue.Scale > 0) and (magB mod 10 = 0) and (magB <> 0) do begin
            magB := magB div 10;
            dec(resultValue.Scale);
        end;
        if (magB <> 0) and (magA > limit div magB) then exit;
        if not SignedMagnitude(magA * magB, negative, resultValue.Coefficient) then exit;
    end else begin
        scale := a.Scale;
        if b.Scale > scale then scale := b.Scale;
        if not ScaleCoefficient(a, scale) or not ScaleCoefficient(b, scale) then exit;
        resultValue.Scale := scale;
        case operation of
            '+': begin
                if ((b.Coefficient > 0) and (a.Coefficient > High(sint64) - b.Coefficient)) or
                   ((b.Coefficient < 0) and (a.Coefficient < Low(sint64) - b.Coefficient)) then exit;
                resultValue.Coefficient := a.Coefficient + b.Coefficient;
            end;
            '-': begin
                if ((b.Coefficient > 0) and (a.Coefficient < Low(sint64) + b.Coefficient)) or
                   ((b.Coefficient < 0) and (a.Coefficient > High(sint64) + b.Coefficient)) then exit;
                resultValue.Coefficient := a.Coefficient - b.Coefficient;
            end;
            '%': begin
                if (b.Coefficient = 0) or ((a.Coefficient = Low(sint64)) and (b.Coefficient = -1)) then exit;
                resultValue.Coefficient := a.Coefficient mod b.Coefficient;
            end;
            else exit;
        end;
    end;
    Normalize(resultValue);
    DecimalOperation := resultValue.Scale <= ASH_DECIMAL_SCALE;
end;

end.
