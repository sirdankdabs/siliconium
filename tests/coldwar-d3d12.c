// Stand-alone 64-bit Windows smoke test, no game installation or account.
#define COBJMACROS
#define INITGUID
#include <windows.h>
#include <d3d12.h>
#include <stdio.h>

int main(void)
{
    ID3D12Device *device = NULL;
    ID3D12CommandQueue *queue = NULL;
    ID3D12Fence *fence = NULL;
    HANDLE event = NULL;
    D3D12_COMMAND_QUEUE_DESC desc = {0};
    HRESULT hr = D3D12CreateDevice(NULL, D3D_FEATURE_LEVEL_11_0,
                                    &IID_ID3D12Device, (void **)&device);
    if (FAILED(hr)) goto done;
    hr = ID3D12Device_CreateCommandQueue(device, &desc, &IID_ID3D12CommandQueue, (void **)&queue);
    if (FAILED(hr)) goto done;
    hr = ID3D12Device_CreateFence(device, 0, D3D12_FENCE_FLAG_NONE, &IID_ID3D12Fence, (void **)&fence);
    if (FAILED(hr)) goto done;
    event = CreateEventW(NULL, FALSE, FALSE, NULL);
    if (!event) { hr = HRESULT_FROM_WIN32(GetLastError()); goto done; }
    hr = ID3D12Fence_SetEventOnCompletion(fence, 1, event);
    if (FAILED(hr)) goto done;
    hr = ID3D12CommandQueue_Signal(queue, fence, 1);
    if (FAILED(hr)) goto done;
    if (WaitForSingleObject(event, 10000) != WAIT_OBJECT_0) hr = E_FAIL;
done:
    if (event) CloseHandle(event);
    if (fence) ID3D12Fence_Release(fence);
    if (queue) ID3D12CommandQueue_Release(queue);
    if (device) ID3D12Device_Release(device);
    printf("Cold War fixture D3D12 queue and fence HRESULT=0x%08lx\n", (unsigned long)hr);
    return FAILED(hr);
}
