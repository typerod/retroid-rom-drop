@echo off
setlocal
cd /d "%~dp0"

echo Installing Python dependencies...
pip install -r requirements.txt

echo Converting app_icon.png to app_icon.ico...
python -c "from PIL import Image; img = Image.open('app_icon.png'); img.save('app_icon.ico', format='ICO', sizes=[(16,16),(32,32),(48,48),(64,64),(128,128),(256,256)])"

echo Building RetroidROMDrop.exe...
pyinstaller --noconfirm --onefile --windowed --name "RetroidROMDrop" --icon "app_icon.ico" --add-data "app_icon.ico;." retroid_rom_drop.py

echo.
echo Built: dist\RetroidROMDrop.exe
endlocal
