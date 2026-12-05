#pragma once

#include <windows.h>
#include <unknwn.h>

namespace ATL
{

template <class T>
class CComPtr
{
public:
    T* p = nullptr;

    CComPtr() noexcept = default;
    CComPtr(T* lp) noexcept : p{lp} { if (p) p->AddRef(); }
    CComPtr(const CComPtr& o) noexcept : p{o.p} { if (p) p->AddRef(); }
    CComPtr(CComPtr&& o) noexcept : p{o.p} { o.p = nullptr; }
    ~CComPtr() { if (p) p->Release(); }

    operator T*() const noexcept { return p; }
    T& operator*() const noexcept { return *p; }
    T** operator&() noexcept { return &p; }
    T* operator->() const noexcept { return p; }
    bool operator!() const noexcept { return p == nullptr; }
    bool operator<(T* o) const noexcept { return p < o; }
    bool operator==(T* o) const noexcept { return p == o; }
    bool operator!=(T* o) const noexcept { return p != o; }

    T* operator=(T* lp) noexcept
    {
        if (p != lp)
        {
            if (lp) lp->AddRef();
            T* old = p;
            p = lp;
            if (old) old->Release();
        }
        return p;
    }
    T* operator=(const CComPtr& o) noexcept { return *this = o.p; }
    T* operator=(CComPtr&& o) noexcept
    {
        if (p != o.p)
        {
            T* old = p;
            p = o.p;
            o.p = nullptr;
            if (old) old->Release();
        }
        return p;
    }

    void Release() noexcept
    {
        T* old = p;
        p = nullptr;
        if (old) old->Release();
    }
    void Attach(T* lp) noexcept
    {
        if (p) p->Release();
        p = lp;
    }
    T* Detach() noexcept
    {
        T* old = p;
        p = nullptr;
        return old;
    }
    HRESULT CopyTo(T** pp) const noexcept
    {
        if (!pp) return E_POINTER;
        *pp = p;
        if (p) p->AddRef();
        return S_OK;
    }
    template <class Q>
    HRESULT QueryInterface(Q** pp) const noexcept
    {
        return p->QueryInterface(__uuidof(Q), reinterpret_cast<void**>(pp));
    }
    bool IsEqualObject(IUnknown* other) const noexcept
    {
        if (!p && !other) return true;
        if (!p || !other) return false;
        CComPtr<IUnknown> a, b;
        p->QueryInterface(__uuidof(IUnknown), reinterpret_cast<void**>(&a.p));
        other->QueryInterface(__uuidof(IUnknown), reinterpret_cast<void**>(&b.p));
        return a.p == b.p;
    }
};

template <class T, const IID* piid = &__uuidof(T)>
class CComQIPtr : public CComPtr<T>
{
public:
    CComQIPtr() noexcept = default;
    CComQIPtr(T* lp) noexcept : CComPtr<T>{lp} {}
    CComQIPtr(IUnknown* lp) noexcept
    {
        if (lp) lp->QueryInterface(*piid, reinterpret_cast<void**>(&this->p));
    }
    T* operator=(T* lp) noexcept { return CComPtr<T>::operator=(lp); }
    T* operator=(IUnknown* lp) noexcept
    {
        T* q = nullptr;
        if (lp) lp->QueryInterface(*piid, reinterpret_cast<void**>(&q));
        this->Attach(q);
        return this->p;
    }
};

} // namespace ATL

using ATL::CComPtr;
using ATL::CComQIPtr;

#pragma push_macro("__uuidof")
#undef __uuidof
namespace atl_compat
{
template <class T> struct UuidOf
{
    static constexpr const GUID& get() { return __uuidof(T); }
};
template <class U> struct UuidOf<ATL::CComPtr<U>>
{
    static constexpr const GUID& get() { return __mingw_uuidof<U>(); }
};
template <class U> struct UuidOf<ATL::CComQIPtr<U>>
{
    static constexpr const GUID& get() { return __mingw_uuidof<U>(); }
};
} // namespace atl_compat
#pragma pop_macro("__uuidof")

template <typename T>
constexpr const GUID& __mingw_uuidof()
{
    return atl_compat::UuidOf<T>::get();
}

#include <d3d11shader.h>

template <>
inline const GUID& __mingw_uuidof<ID3D11ShaderReflection>()
{
    return IID_ID3D11ShaderReflection;
}