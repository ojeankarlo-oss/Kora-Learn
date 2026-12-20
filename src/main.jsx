import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
import './index.css'
import App from './App.jsx'
import { capturarConviteDaUrl } from './lib/vinculos.js'

// Convite (SC-008): token no fragmento da URL. Captura, limpa a barra de endereço
// na hora e guarda só em sessionStorage, ANTES do roteador ler o hash.
capturarConviteDaUrl()

createRoot(document.getElementById('root')).render(
  <StrictMode>
    <App />
  </StrictMode>,
)
