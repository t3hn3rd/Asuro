//  Copyright 2021 Kieron Morris
//  Copyright 2026 Aaron Hance
//
//  Licensed under the Apache License, Version 2.0 (the "License");
//  you may not use this file except in compliance with the License.
//  You may obtain a copy of the License at
//
//  http://www.apache.org/licenses/LICENSE-2.0
//
//  Unless required by applicable law or agreed to in writing, software
//  distributed under the License is distributed on an "AS IS" BASIS,
//  WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
//  See the License for the specific language governing permissions and
//  limitations under the License.

{ 
	Driver->Video->Videotypes - Provides core.types relating to the driver.video framework & driver interface.
	
	@author(Kieron Morris <kjm@kieronmorris.me>)
    @author(Aaron Hance <ah@aaronhance.me>)
}
unit driver.video.types;

interface

uses
    core.gfx.color;

type
    //Arbitrary pointer to a raw driver.video buffer in memory
    VideoBuffer = PtrUInt;

    //Struct representing a Memory Mapped Video Buffer
    TVideoBuffer = record
        //Has this buffer been initialized? Has it been paged/created in memory?
        Initialized     : Boolean;
        //Location of the driver.video buffer in memory as a QWORD.
        Location        : VideoBuffer;
        //How many bits per pixel?
        BitsPerPixel    : uint8;
        //Width of the buffer.
        Width           : uint32;
        //Height of the buffer.
        Height          : uint32;
        Pitch           : uint32;
    end;
    //Pointer to a driver.video buffer
    PVideoBuffer = ^TVideoBuffer;

    //(Abstract) Draw a pixel to screenspace
    FDrawPixel = procedure(Buffer : PVideoBuffer; X : uint32; Y : uint32; Pixel : TRGB32);
    //(Abstract) Flush backbuffer to MMIO Buffer
    FFlush     = procedure(FrontBuffer : PVideoBuffer; BackBuffer : PVideoBuffer);
    //(Abstract) Draw a line to the screen
    FDrawLine = procedure(Buffer : PVideoBuffer; x1,y1,x2,y2 : uint32; thickness : uint32; Color : TRGB32);
    //(Abstract) Draw a rect to the screen
    FDrawRect = procedure(Buffer : PVideoBuffer; x1,y1,x2,y2 : uint32; line_thickness : uint32; Color : TRGB32);
    //(Abstract) Draw a filled rect to the screen
    FFillRect = procedure(Buffer : PVideoBuffer; x1,y1,x2,y2 : uint32; line_thickness : uint32; Line_Color : TRGB32; Fill_Color : TRGB32);

    //Routines for drawing to the screen
    TDrawRoutines = record
        DrawPixel : FDrawPixel;
        Flush     : FFlush;
        DrawLine  : FDrawLine;
        DrawRect  : FDrawRect;
        FillRect  : FFillRect;
    end;
    //Pointer to drawing routines
    PDrawRoutines = ^TDrawRoutines;

    //Struct representing the whole driver.video driver.
    TVideoInterface = record
        //Default buffer to be used when rendering, front buffer for no double buffering, back buffer otherwise.
        DefaultBuffer   : PVideoBuffer;
        //Memory Mapped IO Buffer for raw rasterization.
        FrontBuffer     : TVideoBuffer;
        //Back buffer used for double buffering, this is flushed to FrontBuffer with flush();
        BackBuffer      : TVideoBuffer;
        //Drawing Routines
        DrawRoutines    : TDrawRoutines;
    end;
    //Pointer to a driver.video interface struct.
    PVideoInterface = ^TVideoInterface;

    //(Abstract) Enable method for a driver, called from driver.video to enable driver.
    FEnableDriver = function(VideoInterface : PVideoInterface) : boolean;
    //(Abstract) Register driver, called from a driver to register with the driver.video interface.
    FRegisterDriver = function(DriverIdentifier : pchar; EnableCallback : FEnableDriver) : boolean;
    //(Abstract) Init driver, called from _somewhere_ to start the driver and register it with the driver.video interface.
    FInitDriver = procedure(Register : FRegisterDriver);

implementation

end.